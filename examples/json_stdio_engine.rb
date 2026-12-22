# frozen_string_literal: true

# Run: ruby -I ruby/engine/lib examples/json_stdio_engine.rb
#
# Language-neutral newline-delimited JSON (NDJSON) bridge to the pure-Ruby RBBB
# reference engine. Reads one JSON request per line from STDIN and writes one
# JSON response per line to STDOUT until EOF.
#
# Supported operations:
#   - "decide": evaluate one command against a configuration and optional state
#     snapshot (pass state: null for a fresh bidding unit).
#   - "run_scenario": execute an ordered list of commands from initial state
#     and return accumulated public events, privileged events, rejections,
#     final aggregate state, and public state projection.
#
# Visibility boundary: `state`, `final_state`, and `privileged_events` contain
# private bidder identities, maximum bids, and reserves. Callers must persist
# them privately and expose only `public_events`, `public_state`, and (to the
# submitting bidder only) `bidder_notice` or `rejection`.

require "json"
require "rbbb"

module RBBBJsonBridge
  module_function

  def handle_json_line(line)
    request = JSON.parse(line)
    unless request.is_a?(Hash)
      return error_response("invalid_request", "request must be a JSON object")
    end

    handle(request)
  rescue JSON::ParserError => e
    error_response("invalid_json", e.message)
  end

  def handle(request)
    unless request.is_a?(Hash)
      return error_response("invalid_request", "request must be a JSON object")
    end

    op = request["op"] || (request.key?("commands") ? "run_scenario" : "decide")
    case op
    when "decide"
      handle_decide(request)
    when "run_scenario"
      handle_run_scenario(request)
    else
      error_response("unsupported_operation", "unknown op #{op.inspect}; expected \"decide\" or \"run_scenario\"")
    end
  rescue RBBB::InvalidConfiguration => e
    error_response("invalid_configuration", e.message)
  rescue RBBB::InvalidState => e
    error_response("invalid_state", e.message)
  rescue RBBB::InvalidCommand, RBBB::InvalidMoney, ArgumentError => e
    error_response("invalid_command", e.message)
  end

  def handle_decide(request)
    configuration = build_configuration(request)
    engine = RBBB::Engine.new(configuration)
    state = restore_state(engine, configuration, request["state"])
    command = request["command"]
    unless command.is_a?(Hash)
      return error_response("invalid_command", "command must be a JSON object")
    end

    decision = engine.decide(state, command)
    next_state = decision.accepted? ? engine.apply(state, decision.events) : state

    {
      "ok" => true,
      "accepted" => decision.accepted?,
      "public_events" => decision.public_events.map(&:to_h),
      "privileged_events" => decision.privileged_events.map(&:to_h),
      "bidder_notice" => decision.bidder_notice,
      "rejection" => decision.rejection,
      "state" => next_state.to_h,
      "public_state" => next_state.public_view
    }
  end

  def handle_run_scenario(request)
    configuration = build_configuration(request)
    commands = request["commands"]
    unless commands.is_a?(Array) && commands.all? { |command| command.is_a?(Hash) }
      return error_response("invalid_command", "commands must be an array of JSON objects")
    end

    engine = RBBB::Engine.new(configuration)
    state = engine.initial_state
    public_events = []
    privileged_events = []
    rejections = []

    commands.each do |command|
      decision = engine.decide(state, command)
      if decision.accepted?
        public_events.concat(decision.public_events.map(&:to_h))
        privileged_events.concat(decision.privileged_events.map(&:to_h))
        state = engine.apply(state, decision.events)
      else
        rejections << decision.rejection
      end
    end

    {
      "ok" => true,
      "public_events" => public_events,
      "privileged_events" => privileged_events,
      "rejections" => rejections,
      "final_state" => state.to_h,
      "public_state" => state.public_view
    }
  end

  def build_configuration(request)
    raw = request["configuration"]
    raise RBBB::InvalidConfiguration, "configuration must be a JSON object" unless raw.is_a?(Hash)

    RBBB::Configuration.from_h(raw)
  end

  def restore_state(engine, configuration, raw_state)
    return engine.initial_state if raw_state.nil?
    raise RBBB::InvalidState, "state must be null or a JSON object" unless raw_state.is_a?(Hash)

    RBBB::State.from_h(raw_state, bid_ladder: configuration.bid_ladder)
  end

  def error_response(code, message)
    {"ok" => false, "error" => code, "message" => message}
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true
  $stdin.each_line do |line|
    next if line.strip.empty?

    $stdout.puts(JSON.generate(RBBBJsonBridge.handle_json_line(line)))
  end
end
