# frozen_string_literal: true

# Language-neutral RBBB timed-proxy conformance runner and JSON exporter.
#
# Uses Ruby stdlib only (no gems, no -I load path required).
#
# Usage:
#   # Run all 44 timed-proxy scenarios against any NDJSON stdin/stdout engine:
#   ruby conformance/run.rb -- python3 path/to/adapter.py
#   ruby conformance/run.rb -- node path/to/adapter.mjs
#   ruby conformance/run.rb -- ruby -I ruby/engine/lib examples/json_stdio_engine.rb
#
#   # Filter scenarios by filename substring:
#   ruby conformance/run.rb --filter 038 -- ruby -I ruby/engine/lib examples/json_stdio_engine.rb
#
#   # Export all scenarios with resolved fixtures as one JSON document:
#   ruby conformance/run.rb --dump-json > conformance-scenarios.json

require "json"
require "open3"
require "optparse"
require "pathname"
require "yaml"

module RBBBConformanceCLI
  ROOT = Pathname(__dir__).join("..").expand_path
  SCENARIOS_DIR = ROOT.join("conformance/scenarios/timed-proxy")
  FIXTURES_DIR = ROOT.join("conformance/fixtures")
  SPEC_VERSION_PATH = ROOT.join("specification/VERSION")

  # Matches scripts/validate_documents.rb so third-party engines are checked
  # against the same public-visibility boundary as the reference suite.
  FORBIDDEN_PUBLIC_KEYS = /maximum|reserve_minor_units|operator_id|reason|bidder_id|leader_id|winner_id|bid_id|bidder_notice|positions|executed_minor_units|authorization_history|reserve_history|voided_bid_ids/

  module_function

  def specification_version
    SPEC_VERSION_PATH.read.strip
  end

  def load_scenarios(filter: nil)
    paths = Dir.children(SCENARIOS_DIR)
      .select { |name| name.end_with?(".yaml") }
      .sort
    paths = paths.select { |name| name.include?(filter) } if filter && !filter.empty?

    paths.map do |filename|
      path = SCENARIOS_DIR.join(filename)
      scenario = YAML.safe_load_file(path, aliases: false)
      fixture_name = scenario.dig("configuration", "fixture")
      configuration = if fixture_name
        YAML.safe_load_file(FIXTURES_DIR.join("#{fixture_name}.yaml"), aliases: false)
      else
        scenario.fetch("configuration")
      end

      {
        "id" => File.basename(filename, ".yaml"),
        "path" => path.relative_path_from(ROOT).to_s,
        "name" => scenario.fetch("name"),
        "specification_version" => scenario.fetch("specification_version"),
        "rfcs" => scenario.fetch("rfcs"),
        "configuration" => configuration,
        "starting_state" => scenario.fetch("starting_state"),
        "commands" => scenario.fetch("commands"),
        "expected" => scenario.fetch("expected")
      }
    end
  end

  def dump_json(filter: nil)
    scenarios = load_scenarios(filter: filter)
    JSON.pretty_generate(
      {
        "specification_version" => specification_version,
        "suite" => "timed-proxy",
        "scenario_count" => scenarios.length,
        "scenarios" => scenarios
      }
    )
  end

  def run_against(command, filter: nil, verbose: false, out: $stdout, err: $stderr)
    scenarios = load_scenarios(filter: filter)
    if scenarios.empty?
      err.puts "No conformance scenarios matched filter #{filter.inspect}."
      return 1
    end

    passed = 0
    failures = []

    Open3.popen3(*command) do |stdin, stdout, stderr, wait_thread|
      stderr_thread = Thread.new { stderr.read }
      stdin.sync = true

      scenarios.each do |scenario|
        request = {
          "op" => "run_scenario",
          "scenario" => scenario.fetch("id"),
          "configuration" => scenario.fetch("configuration"),
          "commands" => scenario.fetch("commands")
        }

        begin
          stdin.puts(JSON.generate(request))
        rescue Errno::EPIPE
          failures << [scenario.fetch("id"), ["engine process closed stdin before finishing"]]
          break
        end

        line = stdout.gets
        if line.nil?
          failures << [scenario.fetch("id"), ["engine process closed stdout without a response"]]
          break
        end

        scenario_errors = verify_response(scenario, line)
        if scenario_errors.empty?
          passed += 1
          out.puts "PASS #{scenario.fetch('id')} — #{scenario.fetch('name')}" if verbose
        else
          failures << [scenario.fetch("id"), scenario_errors]
          out.puts "FAIL #{scenario.fetch('id')} — #{scenario.fetch('name')}"
          scenario_errors.each { |message| out.puts "  - #{message}" }
        end
      end

      stdin.close unless stdin.closed?
      status = wait_thread.value
      stderr_output = stderr_thread.value.to_s.strip

      unless status.success?
        failures << ["process", ["engine command exited with status #{status.exitstatus}"]]
        err.puts stderr_output unless stderr_output.empty?
      end
    end

    out.puts "RBBB timed-proxy conformance (spec #{specification_version}): #{passed}/#{scenarios.length} passed, #{failures.length} failed"
    failures.empty? ? 0 : 1
  end

  def verify_response(scenario, raw_line)
    response = JSON.parse(raw_line)
    return ["response must be a JSON object"] unless response.is_a?(Hash)
    if response.key?("ok") && response["ok"] == false
      return ["adapter error (#{response['error']}): #{response['message']}"]
    end

    errors = []
    expected = scenario.fetch("expected")

    actual_public = response["public_events"]
    if actual_public.is_a?(Array)
      check_collection(expected.fetch("public_events"), actual_public, "public_events", errors)
      actual_public.each_with_index do |event, index|
        leaked = deep_keys(event).grep(FORBIDDEN_PUBLIC_KEYS).uniq
        if leaked.any?
          errors << "public_events[#{index}] leaked privileged keys: #{leaked.join(', ')}"
        end
      end
    else
      errors << "response.public_events must be an array"
    end

    if response.key?("public_state") && !response["public_state"].nil?
      if response["public_state"].is_a?(Hash)
        leaked = deep_keys(response["public_state"]).grep(FORBIDDEN_PUBLIC_KEYS).uniq
        if leaked.any?
          errors << "public_state leaked privileged keys: #{leaked.join(', ')}"
        end
      else
        errors << "response.public_state must be an object or null"
      end
    end

    if expected.key?("privileged_events")
      actual_privileged = response["privileged_events"]
      if actual_privileged.is_a?(Array)
        expected_privileged = expected.fetch("privileged_events")
        expected_types = expected_privileged.map { |event| event.fetch("type") }.uniq
        relevant = actual_privileged.select { |event| event.is_a?(Hash) && expected_types.include?(event["type"]) }
        check_collection(expected_privileged, relevant, "privileged_events", errors)
      else
        errors << "response.privileged_events must be an array"
      end
    end

    expected_rejections = expected.fetch("rejections", [])
    actual_rejections = response.fetch("rejections", [])
    if actual_rejections.is_a?(Array)
      check_collection(expected_rejections, actual_rejections, "rejections", errors)
    else
      errors << "response.rejections must be an array"
    end

    actual_final_state = response["final_state"]
    if actual_final_state.is_a?(Hash)
      check_subset(expected.fetch("final_state"), actual_final_state, "final_state", errors)
    else
      errors << "response.final_state must be an object"
    end

    errors
  rescue JSON::ParserError => e
    ["invalid JSON response: #{e.message}"]
  end

  def check_collection(expected, actual, label, errors)
    if expected.length != actual.length
      errors << "#{label} count: expected #{expected.length}, got #{actual.length}"
      return
    end

    expected.zip(actual).each_with_index do |(expected_item, actual_item), index|
      unless actual_item.is_a?(Hash)
        errors << "#{label}[#{index}] must be an object"
        next
      end
      check_subset(expected_item, actual_item, "#{label}[#{index}]", errors)
    end
  end

  def check_subset(expected, actual, label, errors)
    expected.each do |key, expected_value|
      unless actual.key?(key)
        errors << "#{label} is missing #{key}"
        next
      end

      actual_value = actual.fetch(key)
      if expected_value.is_a?(Hash)
        if actual_value.is_a?(Hash)
          check_subset(expected_value, actual_value, "#{label}.#{key}", errors)
        else
          errors << "#{label}.#{key}: expected object, got #{actual_value.inspect}"
        end
      elsif expected_value != actual_value
        errors << "#{label}.#{key}: expected #{expected_value.inspect}, got #{actual_value.inspect}"
      end
    end
  end

  def deep_keys(value)
    case value
    when Hash
      value.flat_map { |key, nested| [key.to_s, *deep_keys(nested)] }
    when Array
      value.flat_map { |nested| deep_keys(nested) }
    else
      []
    end
  end

  def main(argv)
    dump = false
    filter = nil
    verbose = false

    parser = OptionParser.new do |opts|
      opts.banner = "Usage: ruby conformance/run.rb [options] -- <engine-command> [args...]"
      opts.on("--dump-json", "Export resolved timed-proxy scenarios as JSON and exit") { dump = true }
      opts.on("--filter SUBSTRING", "Run or export only scenarios whose filename includes SUBSTRING") { |v| filter = v }
      opts.on("-v", "--verbose", "Print every passing scenario") { verbose = true }
      opts.on("-h", "--help", "Show this help") do
        puts opts
        return 0
      end
    end

    command = parser.parse(argv)

    if dump
      puts dump_json(filter: filter)
      return 0
    end

    if command.empty?
      warn parser.banner
      warn "Example: ruby conformance/run.rb -- ruby -I ruby/engine/lib examples/json_stdio_engine.rb"
      return 2
    end

    run_against(command, filter: filter, verbose: verbose)
  end
end

exit(RBBBConformanceCLI.main(ARGV)) if $PROGRAM_NAME == __FILE__
