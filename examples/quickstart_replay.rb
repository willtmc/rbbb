# frozen_string_literal: true

# Run: ruby -I ruby/engine/lib examples/quickstart_replay.rb
#
# End-to-end synthetic walkthrough: configure four timed lots on a fixed bid
# ladder with a 5-minute soft-close extension, process competing bids (including
# an odd maximum and late bids that extend closing), close each lot, and prove
# that replaying the ordered command logs into fresh engines reproduces every
# closing state and event bit-for-bit.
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

catalog = [
  {
    lot: "1001",
    title: "Vulcanized rubber shop mats (set of 4)",
    commands: [
      { type: "place_bid", command_id: "1001-1", bidder_id: "bidder-a",
        maximum_minor_units: 12_000, effective_at: "2032-01-01T12:10:00Z" },
      { type: "close_bidding", command_id: "1001-2", effective_at: "2032-01-01T13:00:00Z" }
    ]
  },
  {
    lot: "1002",
    title: "Baldwin baby grand piano",
    commands: [
      # Odd maximum ($249.00) on a $10/$25 ladder executes up to $240.00.
      { type: "place_bid", command_id: "1002-1", bidder_id: "bidder-a",
        maximum_minor_units: 24_900, effective_at: "2032-01-01T12:15:00Z" },
      # Late bid inside the 5-minute window extends close to 13:03:00Z.
      { type: "place_bid", command_id: "1002-2", bidder_id: "bidder-b",
        maximum_minor_units: 25_000, effective_at: "2032-01-01T12:58:00Z" },
      # Counter-bid extends close again to 13:06:00Z.
      { type: "place_bid", command_id: "1002-3", bidder_id: "bidder-a",
        maximum_minor_units: 30_000, effective_at: "2032-01-01T13:01:00Z" },
      { type: "close_bidding", command_id: "1002-4", effective_at: "2032-01-01T13:06:00Z" }
    ]
  },
  {
    lot: "1003",
    title: "19th-century horse-drawn buggy",
    commands: [
      { type: "place_bid", command_id: "1003-1", bidder_id: "bidder-c",
        maximum_minor_units: 35_000, effective_at: "2032-01-01T12:25:00Z" },
      { type: "place_bid", command_id: "1003-2", bidder_id: "bidder-b",
        maximum_minor_units: 30_000, effective_at: "2032-01-01T12:40:00Z" },
      { type: "close_bidding", command_id: "1003-3", effective_at: "2032-01-01T13:00:00Z" }
    ]
  },
  {
    lot: "1004",
    title: "1968 Chevelle chrome bumpers (pair)",
    commands: [
      { type: "place_bid", command_id: "1004-1", bidder_id: "bidder-b",
        maximum_minor_units: 18_000, effective_at: "2032-01-01T12:50:00Z" },
      { type: "place_bid", command_id: "1004-2", bidder_id: "bidder-a",
        maximum_minor_units: 20_000, effective_at: "2032-01-01T12:56:00Z" },
      { type: "close_bidding", command_id: "1004-3", effective_at: "2032-01-01T13:01:00Z" }
    ]
  }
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

catalog.each do |item|
  live_state, live_events = run_log(config, item[:commands])
  replayed_state, replayed_events = run_log(config, item[:commands])

  abort("Replay mismatch on lot #{item[:lot]}!") unless live_state.to_h == replayed_state.to_h && live_events == replayed_events

  puts format("Lot %s | %-40s | winner=%-8s | $%6.2f | closed %s | replay=ok (%d events)",
              item[:lot], item[:title], live_state.winner_id,
              live_state.standing_minor_units / 100.0,
              RBBB::Timestamp.dump(live_state.closes_at),
              live_events.size)
end
