# frozen_string_literal: true

# Run: ruby -I ruby/engine/lib examples/quickstart_replay.rb
#
# End-to-end synthetic walkthrough: configure a timed lot with a fixed bid
# ladder and 5-minute soft-close extension, process competing bids (including
# an odd maximum and a late bid that extends closing), close the lot, and
# prove that replaying the ordered command log into a fresh engine produces the
# exact same final state and outcome.
require "rbbb"

config = RBBB::Configuration.new(
  currency: "USD",
  opening_minor_units: 10_000, # $100.00
  increments: [
    { from_minor_units: 0, amount_minor_units: 1_000 },       # +$10
    { from_minor_units: 25_000, amount_minor_units: 2_500 }   # +$25 from $250
  ],
  opens_at: "2032-01-01T12:00:00Z",
  closes_at: "2032-01-01T13:00:00Z",
  extension: { trigger_window_seconds: 300, duration_seconds: 300 }
)

commands = [
  # Bidder A enters an odd maximum ($249.00); ladder allows execution up to $240.00.
  { type: "place_bid", command_id: "cmd-1", bidder_id: "bidder-a",
    maximum_minor_units: 24_900, effective_at: "2032-01-01T12:15:00Z" },
  # Bidder B pushes to $250.00 inside the 5-minute soft-close window, extending close to 13:03:00Z.
  { type: "place_bid", command_id: "cmd-2", bidder_id: "bidder-b",
    maximum_minor_units: 25_000, effective_at: "2032-01-01T12:58:00Z" },
  # Bidder A responds with $300.00 before the extended close, extending close to 13:06:00Z.
  { type: "place_bid", command_id: "cmd-3", bidder_id: "bidder-a",
    maximum_minor_units: 30_000, effective_at: "2032-01-01T13:01:00Z" },
  # Close once the extended clock expires.
  { type: "close_bidding", command_id: "cmd-4", effective_at: "2032-01-01T13:06:00Z" }
]

def run_log(config, commands)
  engine = RBBB::Engine.new(config)
  state = engine.initial_state
  events = []

  commands.each do |command|
    decision = engine.decide(state, command)
    abort("Unexpected rejection on #{command[:command_id]}: #{decision.rejection.inspect}") if decision.rejected?

    state = engine.apply(state, decision.events)
    events.concat(decision.events)
  end

  [ state, events ]
end

live_state, live_events = run_log(config, commands)
replayed_state, replayed_events = run_log(config, commands)

abort("Replay mismatch!") unless live_state.to_h == replayed_state.to_h && live_events == replayed_events

puts "Status:         #{live_state.status}"
puts "Winner:         #{live_state.winner_id}"
puts format("Hammer price:   $%.2f %s", live_state.standing_minor_units / 100.0, config.currency)
puts "Closed at:      #{RBBB::Timestamp.dump(live_state.closes_at)}"
puts "Events emitted: #{live_events.size}"
puts "Replay match:   verified (exact state and event equality)"
