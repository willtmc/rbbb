# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "net/http"
require "open3"
require "rbconfig"
require "uri"

class JsonConformanceBridgeTest < Minitest::Test
  REPO_ROOT = File.expand_path("../../..", __dir__)
  LIB_DIR = File.join(REPO_ROOT, "ruby", "engine", "lib")
  STDIO_SCRIPT = File.join(REPO_ROOT, "examples", "json_stdio_engine.rb")
  HTTP_SIDECAR_SCRIPT = File.join(REPO_ROOT, "examples", "json_http_sidecar.rb")
  CONFORMANCE_RUNNER = File.join(REPO_ROOT, "conformance", "run.rb")

  def setup
    skip "bridge examples only run from a repository checkout" unless File.file?(STDIO_SCRIPT)
  end

  def sample_configuration
    {
      "currency" => "USD",
      "opening_minor_units" => 10_000,
      "reserve_minor_units" => nil,
      "increments" => [
        {"from_minor_units" => 0, "amount_minor_units" => 1_000},
        {"from_minor_units" => 25_000, "amount_minor_units" => 2_500}
      ],
      "opens_at" => "2032-01-01T12:00:00Z",
      "closes_at" => "2032-01-01T13:00:00Z",
      "extension" => {"trigger_window_seconds" => 300, "duration_seconds" => 300}
    }
  end

  def test_stdio_bridge_decide_round_trip_and_error_resilience
    Open3.popen3(RbConfig.ruby, "-I", LIB_DIR, STDIO_SCRIPT) do |stdin, stdout, stderr, wait_thread|
      stdin.sync = true
      send_req = lambda do |payload|
        stdin.puts(payload.is_a?(String) ? payload : JSON.generate(payload))
        JSON.parse(stdout.gets)
      end

      # 1. Odd maximum emits private bidder_notice and executes on ladder.
      r1 = send_req.call({
        "op" => "decide",
        "configuration" => sample_configuration,
        "state" => nil,
        "command" => {
          "command_id" => "cmd-1",
          "type" => "place_bid",
          "bidder_id" => "bidder-a",
          "maximum_minor_units" => 24_900,
          "effective_at" => "2032-01-01T12:15:00Z"
        }
      })
      assert_equal true, r1["ok"]
      assert_equal true, r1["accepted"]
      assert_nil r1["rejection"]
      assert_equal 24_000, r1.dig("bidder_notice", "executable_maximum_minor_units")
      assert_equal 10_000, r1.dig("public_state", "standing_minor_units")
      refute r1["public_state"].key?("leader_id")

      # 2. Competing late bid extends soft close.
      r2 = send_req.call({
        "op" => "decide",
        "configuration" => sample_configuration,
        "state" => r1["state"],
        "command" => {
          "command_id" => "cmd-2",
          "type" => "place_bid",
          "bidder_id" => "bidder-b",
          "maximum_minor_units" => 25_000,
          "effective_at" => "2032-01-01T12:58:00Z"
        }
      })
      assert_equal true, r2["accepted"]
      assert_equal 25_000, r2.dig("public_state", "standing_minor_units")
      assert_equal "2032-01-01T13:03:00Z", r2.dig("public_state", "closes_at")
      assert_equal "bidder-b", r2.dig("state", "leader_id")

      # 3. Reduction below executed floor returns structured rejection and unchanged state.
      r3 = send_req.call({
        "op" => "decide",
        "configuration" => sample_configuration,
        "state" => r2["state"],
        "command" => {
          "command_id" => "cmd-3",
          "type" => "reduce_maximum",
          "bidder_id" => "bidder-b",
          "maximum_minor_units" => 24_000,
          "effective_at" => "2032-01-01T12:59:00Z"
        }
      })
      assert_equal true, r3["ok"]
      assert_equal false, r3["accepted"]
      assert_equal "maximum_below_executed_amount", r3.dig("rejection", "reason")
      assert_equal 25_000, r3.dig("rejection", "executed_floor_minor_units")
      assert_equal r2["state"], r3["state"]

      # 4. Malformed JSON and invalid ops return ok: false without killing the worker.
      bad_json = send_req.call("{not json")
      assert_equal false, bad_json["ok"]
      assert_equal "invalid_json", bad_json["error"]

      bad_op = send_req.call({"op" => "bogus"})
      assert_equal false, bad_op["ok"]
      assert_equal "unsupported_operation", bad_op["error"]

      # 5. Worker still handles close cleanly after errors.
      r4 = send_req.call({
        "op" => "decide",
        "configuration" => sample_configuration,
        "state" => r2["state"],
        "command" => {
          "command_id" => "cmd-4",
          "type" => "close_bidding",
          "effective_at" => "2032-01-01T13:03:00Z"
        }
      })
      assert_equal true, r4["accepted"]
      assert_equal "closed", r4.dig("public_state", "status")
      assert_equal "sold", r4.dig("public_state", "result")
      assert_equal "bidder-b", r4.dig("state", "winner_id")

      stdin.close
      assert wait_thread.value.success?, stderr.read
    end
  end

  def test_http_sidecar_endpoints_and_error_handling
    require HTTP_SIDECAR_SCRIPT

    sidecar = RBBBHttpSidecar.new(host: "127.0.0.1", port: 0)
    port = sidecar.bound_port
    server_thread = Thread.new { sidecar.start }

    begin
      health = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/health"))
      assert_equal "200", health.code
      health_json = JSON.parse(health.body)
      assert_equal true, health_json["ok"]
      assert_equal RBBB::SPECIFICATION_VERSION, health_json["specification_version"]

      res1 = http_post_json(port, "/decide", {
        "configuration" => sample_configuration,
        "state" => nil,
        "command" => {
          "command_id" => "http-1",
          "type" => "place_bid",
          "bidder_id" => "bidder-a",
          "maximum_minor_units" => 24_900,
          "effective_at" => "2032-01-01T12:10:00Z"
        }
      })
      assert_equal "200", res1.code
      body1 = JSON.parse(res1.body)
      assert_equal true, body1["accepted"]
      assert_equal 10_000, body1.dig("public_state", "standing_minor_units")
      assert_equal 24_000, body1.dig("bidder_notice", "executable_maximum_minor_units")

      res2 = http_post_json(port, "/run_scenario", {
        "configuration" => sample_configuration,
        "commands" => [
          {
            "command_id" => "http-s1",
            "type" => "place_bid",
            "bidder_id" => "bidder-a",
            "maximum_minor_units" => 15_000,
            "effective_at" => "2032-01-01T12:10:00Z"
          },
          {
            "command_id" => "http-s2",
            "type" => "close_bidding",
            "effective_at" => "2032-01-01T13:00:00Z"
          }
        ]
      })
      assert_equal "200", res2.code
      body2 = JSON.parse(res2.body)
      assert_equal "sold", body2.dig("final_state", "result")
      assert_equal "bidder-a", body2.dig("final_state", "winner_id")

      bad_json = http_post_raw(port, "/decide", "{broken")
      assert_equal "400", bad_json.code
      assert_equal "invalid_json", JSON.parse(bad_json.body)["error"]

      wrong_method = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/decide"))
      assert_equal "405", wrong_method.code

      missing = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/nope"))
      assert_equal "404", missing.code
    ensure
      sidecar.stop
      server_thread.join(2)
    end
  end

  def test_conformance_runner_passes_all_scenarios_via_stdio_bridge
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, CONFORMANCE_RUNNER, "--",
      RbConfig.ruby, "-I", LIB_DIR, STDIO_SCRIPT
    )

    assert status.success?, "expected conformance runner to pass:\nstdout:\n#{stdout}\nstderr:\n#{stderr}"
    assert_match(%r{RBBB timed-proxy conformance \(spec #{Regexp.escape(RBBB::SPECIFICATION_VERSION)}\): 44/44 passed, 0 failed}, stdout)
  end

  def test_conformance_runner_dump_json_exports_all_resolved_scenarios
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, CONFORMANCE_RUNNER, "--dump-json")

    assert status.success?, stderr
    bundle = JSON.parse(stdout)
    assert_equal RBBB::SPECIFICATION_VERSION, bundle["specification_version"]
    assert_equal 44, bundle["scenario_count"]
    assert_equal 44, bundle["scenarios"].length
    first = bundle["scenarios"].first
    assert_equal "USD", first.dig("configuration", "currency")
    assert_kind_of Array, first["commands"]
    assert_kind_of Hash, first["expected"]
  end

  def test_conformance_runner_catches_behavioral_mismatch_and_privacy_leak
    leaky_engine = <<~'RUBY'
      require "json"
      $stdout.sync = true
      $stdin.each_line do |line|
        next if line.strip.empty?
        puts JSON.generate(
          public_events: [
            {
              type: "standing_bid_changed",
              standing_minor_units: 10000,
              next_required_minor_units: 11000,
              leader_id: "bidder-a"
            }
          ],
          privileged_events: [
            {type: "maximum_accepted", bidder_id: "bidder-a", maximum_minor_units: 50000, executed_minor_units: 10000}
          ],
          rejections: [],
          final_state: {leader_id: "bidder-a", standing_minor_units: 10000, next_required_minor_units: 11000},
          public_state: {standing_minor_units: 10000, maximum_minor_units: 50000}
        )
      end
    RUBY

    stdout, _stderr, status = Open3.capture3(
      RbConfig.ruby, CONFORMANCE_RUNNER, "--filter", "001-", "--",
      RbConfig.ruby, "-e", leaky_engine
    )

    refute status.success?, "expected conformance runner to reject privileged leaks"
    assert_match(/public_events\[0\] leaked privileged keys: leader_id/, stdout)
    assert_match(/public_state leaked privileged keys: maximum_minor_units/, stdout)
  end

  private

  def http_post_json(port, path, payload)
    http_post_raw(port, path, JSON.generate(payload))
  end

  def http_post_raw(port, path, body)
    uri = URI("http://127.0.0.1:#{port}#{path}")
    request = Net::HTTP::Post.new(uri)
    request["Content-Type"] = "application/json"
    request.body = body
    Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
  end
end
