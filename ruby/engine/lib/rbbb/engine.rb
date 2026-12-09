# frozen_string_literal: true

module RBBB
  # Deterministic RFC 0001 state transitions implemented to a claimed subset.
  class Engine
    SUPPORTED_COMMANDS = %w[
      place_bid
      reduce_maximum
      void_bid
      change_reserve
      change_closing_time
      close_bidding
    ].freeze
    NOTIFICATION_POLICIES = %w[affected removed_bidder all_bidders none].freeze
    STATE_TRANSITION_EVENTS = %w[
      maximum_accepted
      maximum_increased
      maximum_reduced
      bid_voided
      reserve_changed
      closing_time_changed
      bidding_closed
    ].freeze
    MAX_IDENTIFIER_LENGTH = 255
    TWO_DECIMAL_CURRENCIES = %w[USD EUR GBP CAD AUD NZD CHF].freeze

    attr_reader :configuration

    def initialize(configuration)
      @configuration = configuration
      unless configuration.is_a?(Configuration)
        raise InvalidConfiguration, "engine requires an RBBB::Configuration"
      end
    end

    def initial_state
      State.empty(configuration)
    end

    def decide(state, command)
      raise InvalidState, "engine requires an RBBB::State" unless state.is_a?(State)
      validate_ladder_state!(state)
      return reject(nil, "invalid_command") unless command.respond_to?(:transform_keys)

      values = command.transform_keys(&:to_s)
      command_id = values["command_id"]
      return reject(command_id, "unsupported_command") unless SUPPORTED_COMMANDS.include?(values["type"])
      return reject(command_id, "invalid_command") unless valid_command_id?(command_id)
      if values.key?("expected_version")
        expected_version = values["expected_version"]
        unless expected_version.is_a?(Integer) && expected_version.between?(0, MAX_SAFE_INTEGER)
          return reject(command_id, "invalid_command")
        end
        return reject(command_id, "stale_aggregate_version") unless expected_version == state.version
      end
      return reject(command_id, "bidding_closed") if state.closed?
      if time_regressed?(state, authoritative_time(values))
        return reject(command_id, "effective_at_out_of_order")
      end

      case values.fetch("type")
      when "place_bid"
        return reject(command_id, "invalid_command") unless present_string?(values["bidder_id"])

        decide_place_bid(state, values)
      when "reduce_maximum"
        return reject(command_id, "invalid_command") unless present_string?(values["bidder_id"])

        decide_reduce_maximum(state, values)
      when "void_bid"
        decide_void_bid(state, values)
      when "change_reserve"
        decide_change_reserve(state, values)
      when "change_closing_time"
        decide_change_closing_time(state, values)
      when "close_bidding"
        decide_close_bidding(state, values)
      end
    end

    def apply(state, events)
      raise InvalidState, "engine requires an RBBB::State" unless state.is_a?(State)
      return state if events.empty?

      transitions = events.select do |event|
        event.is_a?(Event) && event.privileged? && STATE_TRANSITION_EVENTS.include?(event.type)
      end
      unless transitions.length == 1
        raise InvalidState, "apply accepts the events of exactly one accepted command"
      end

      raise InvalidState, "cannot apply transition to closed state" if state.closed?
      raise InvalidState, "aggregate version exhausted" if state.version >= MAX_SAFE_INTEGER

      transition = transitions.first
      aggregate_version = transition.data.fetch("aggregate_version")
      unless aggregate_version == state.version + 1
        raise InvalidState, "event aggregate version is not the next version"
      end
      validate_transition_time!(state, transition)
      validate_transition_history!(state, transition, aggregate_version)

      # Every transition carries the full aggregate snapshot, so the next state
      # is exactly what a host would restore from this event.
      validate_ladder_state!(State.from_transition(configuration, transition))
    rescue KeyError
      raise InvalidState, "transition event is missing required fields"
    end

    # Rebuild aggregate state from one privileged state-transition event
    # instead of replaying the stream from version 0. Every transition event
    # carries the full snapshot; the result is validated like any state.
    def restore(event)
      unless event.is_a?(Event) && event.privileged? && STATE_TRANSITION_EVENTS.include?(event.type)
        raise InvalidState, "restore requires one privileged state-transition event"
      end

      validate_ladder_state!(State.from_transition(configuration, event))
    end

    private

    def validate_ladder_state!(state)
      ladder = configuration.bid_ladder
      state.positions.each_value do |position|
        unless position.executable_maximum_minor_units == ladder.floor(position.maximum_minor_units) &&
            (position.executed_minor_units.zero? || ladder.floor(position.executed_minor_units) == position.executed_minor_units)
          raise InvalidState, "position does not match fixed bid ladder"
        end
      end
      standing = state.standing_minor_units
      expected_next = standing ? next_required_for(standing) : configuration.opening_minor_units
      unless (!standing || (standing >= configuration.opening_minor_units && ladder.floor(standing) == standing)) &&
          state.next_required_minor_units == expected_next
        raise InvalidState, "standing price does not match fixed bid ladder"
      end
      state
    end

    def decide_place_bid(state, command)
      bidder_id = command.fetch("bidder_id").to_s
      bid_id = if command.key?("bid_id") && !command["bid_id"].nil?
        command["bid_id"]
      else
        command.fetch("command_id")
      end
      maximum = command["maximum_minor_units"]
      command_id = command["command_id"]
      return reject(command_id, "invalid_command") unless present_string?(bid_id)
      return reject(command_id, "bid_id_already_exists") if state.bid_record_for(bid_id)

      effective_at = authoritative_time(command)
      timing_rejection = reject_for_timing(state, command_id, effective_at, bidder: true)
      return timing_rejection if timing_rejection
      return reject(command_id, "invalid_maximum") unless Money.amount?(maximum)

      existing = state.position_for(bidder_id)
      if state.positions.empty? && maximum < configuration.opening_minor_units
        return reject(command_id, "maximum_below_opening")
      end
      if existing && maximum <= existing.maximum_minor_units
        return reject(command_id, "maximum_not_increased")
      end
      same_rung = existing && existing.executable_maximum_minor_units == configuration.bid_ladder.floor(maximum)
      if state.leader_id && bidder_id != state.leader_id && !same_rung &&
          (configuration.bid_ladder.floor(maximum) < state.next_required_minor_units ||
            state.next_required_minor_units == state.standing_minor_units)
        return reject(command_id, "maximum_below_next_required")
      end

      build_bid_decision(state, command, bid_id, bidder_id, maximum, existing, effective_at)
    end

    def decide_reduce_maximum(state, command)
      bidder_id = command.fetch("bidder_id").to_s
      maximum = command["maximum_minor_units"]
      command_id = command["command_id"]
      effective_at = authoritative_time(command)
      timing_rejection = reject_for_timing(state, command_id, effective_at, bidder: true)
      return timing_rejection if timing_rejection
      return reject(command_id, "invalid_maximum") unless Money.amount?(maximum)

      existing = state.position_for(bidder_id)
      return reject(command_id, "maximum_not_found") unless existing
      if maximum >= existing.maximum_minor_units
        return reject(command_id, "maximum_not_reduced")
      end
      if maximum < existing.executed_minor_units
        return reject(
          command_id,
          "maximum_below_executed_amount",
          executed_floor_minor_units: existing.executed_minor_units
        )
      end

      build_reduction_decision(state, command, bidder_id, maximum, existing, effective_at)
    end

    def decide_void_bid(state, command)
      command_id = command.fetch("command_id")
      bid_id = command["bid_id"]
      operator_id = command["operator_id"]
      reason = command["reason"]
      policy = command["notification_policy"]
      unless present_string?(bid_id) && present_string?(operator_id) && present_string?(reason)
        return reject(command_id, "invalid_command")
      end
      unless NOTIFICATION_POLICIES.include?(policy)
        return reject(command_id, "invalid_notification_policy")
      end

      effective_at = authoritative_time(command)
      timing_rejection = reject_for_timing(state, command_id, effective_at)
      return timing_rejection if timing_rejection

      target = state.bid_record_for(bid_id)
      return reject(command_id, "bid_not_found") unless target
      return reject(command_id, "bid_already_voided") if state.voided_bid_ids.include?(bid_id)

      build_void_decision(state, command, target, effective_at)
    end

    def decide_change_reserve(state, command)
      command_id = command.fetch("command_id")
      unless valid_operator_command?(command) && command.key?("reserve_minor_units")
        return reject(command_id, "invalid_command")
      end

      new_reserve = command["reserve_minor_units"]
      unless new_reserve.nil? || Money.amount?(new_reserve)
        return reject(command_id, "invalid_reserve")
      end

      effective_at = authoritative_time(command)
      timing_rejection = reject_for_timing(state, command_id, effective_at)
      return timing_rejection if timing_rejection

      if state.bidding_started? && reserve_increase?(state.reserve_minor_units, new_reserve)
        return reject(command_id, "reserve_may_not_increase_after_first_bid")
      end

      build_reserve_change_decision(state, command, new_reserve, effective_at)
    end

    def decide_change_closing_time(state, command)
      command_id = command.fetch("command_id")
      closes_at_input = command["closes_at"]
      unless valid_operator_command?(command) &&
          (present_string?(closes_at_input) || closes_at_input.is_a?(Time))
        return reject(command_id, "invalid_command")
      end

      new_closes_at = Timestamp.parse(closes_at_input)
      effective_at = authoritative_time(command)
      return reject(command_id, "invalid_command") unless effective_at

      timing_rejection = reject_for_timing(state, command_id, effective_at)
      return timing_rejection if timing_rejection
      if new_closes_at <= effective_at || new_closes_at <= state.opens_at
        return reject(command_id, "invalid_closing_time")
      end
      if state.bidding_started? && new_closes_at < state.closes_at
        return reject(command_id, "closing_time_may_not_shorten_after_first_bid")
      end

      build_closing_time_change_decision(state, command, new_closes_at, effective_at)
    rescue ArgumentError
      reject(command_id, "invalid_closing_time")
    end

    def decide_close_bidding(state, command)
      command_id = command.fetch("command_id")
      effective_at = authoritative_time(command)
      return reject(command_id, "invalid_command") unless effective_at
      if effective_at < state.closes_at
        return reject(command_id, "closing_time_not_reached")
      end

      build_closing_decision(state, command, effective_at)
    end

    def build_bid_decision(state, command, bid_id, bidder_id, maximum, existing, effective_at)
      aggregate_version = next_aggregate_version(state)
      authorization_history = state.authorization_history.dup
      authorization_history << {
        "type" => "place_bid",
        "bid_id" => -bid_id,
        "bidder_id" => -bidder_id,
        "maximum_minor_units" => maximum,
        "priority" => aggregate_version
      }.freeze
      positions = state.positions.transform_values(&:to_h)
      positions[bidder_id] = {
        "maximum_minor_units" => maximum,
        "executable_maximum_minor_units" => configuration.bid_ladder.floor(maximum),
        "priority" => position_priority(existing&.to_h, maximum, aggregate_version),
        "executed_minor_units" => existing&.executed_minor_units || 0
      }

      ranked = positions.sort_by { |id, position| leader_key(id, position) }
      leader_id = ranked.fetch(0).first
      standing = if existing && existing.executable_maximum_minor_units == configuration.bid_ladder.floor(maximum)
        state.standing_minor_units
      else
        standing_after_bid(ranked, state.reserve_minor_units, bidder_id,
          state.leader_id, state.standing_minor_units)
      end
      standing = [standing, state.standing_minor_units || 0].max
      reserve_status = reserve_status_for(ranked.fetch(0).last, state.reserve_minor_units)
      next_required = next_required_for(standing)
      public_result_changed = standing != state.standing_minor_units ||
        leader_id != state.leader_id
      closes_at = extended_closing_time(state, effective_at, public_result_changed)
      return reject(command.fetch("command_id"), "invalid_closing_time") unless closes_at

      apply_executions!(positions, "leader_id" => leader_id, "standing_minor_units" => standing)

      event_type = existing ? "maximum_increased" : "maximum_accepted"
      privileged = Event.new(
        type: event_type,
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at,
          leader_id: leader_id,
          standing_minor_units: standing,
          next_required_minor_units: next_required,
          reserve_status: reserve_status,
          closes_at: closes_at,
          positions: positions,
          authorization_history: authorization_history
        ).merge(
          "bid_id" => bid_id,
          "bidder_id" => bidder_id,
          "maximum_minor_units" => maximum,
          "bidder_notice" => maximum_notice(maximum),
          "executed_minor_units" => positions.fetch(bidder_id).fetch("executed_minor_units")
        )
      )

      events = [privileged]
      if standing != state.standing_minor_units || leader_id != state.leader_id ||
          reserve_status != state.reserve_status
        events << standing_bid_event(
          command,
          aggregate_version,
          standing_minor_units: standing,
          next_required_minor_units: next_required,
          leader_changed: leader_id != state.leader_id,
          reserve_status: reserve_status
        )
      end
      if closes_at != state.closes_at
        events << closing_time_event(command, aggregate_version, closes_at: closes_at)
      end

      Decision.accepted(events)
    end

    def build_reduction_decision(state, command, bidder_id, maximum, existing, effective_at)
      aggregate_version = next_aggregate_version(state)
      authorization_history = state.authorization_history.dup
      authorization_history << {
        "type" => "maximum_reduced",
        "bidder_id" => -bidder_id,
        "maximum_minor_units" => maximum,
        "priority" => aggregate_version
      }.freeze
      positions = state.positions.transform_values(&:to_h)
      positions[bidder_id] = {
        "maximum_minor_units" => maximum,
        "executable_maximum_minor_units" => configuration.bid_ladder.floor(maximum),
        "priority" => position_priority(existing&.to_h, maximum, aggregate_version),
        "executed_minor_units" => existing.executed_minor_units
      }

      leader_id = positions.min_by { |id, position| leader_key(id, position) }.first
      leader_changed = leader_id != state.leader_id
      closes_at = extended_closing_time(state, effective_at, leader_changed)
      return reject(command.fetch("command_id"), "invalid_closing_time") unless closes_at

      event = Event.new(
        type: "maximum_reduced",
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at,
          leader_id: leader_id,
          closes_at: closes_at,
          positions: positions,
          authorization_history: authorization_history
        ).merge(
          "bidder_id" => bidder_id,
          "old_maximum_minor_units" => existing.maximum_minor_units,
          "new_maximum_minor_units" => maximum,
          "bidder_notice" => maximum_notice(maximum),
          "executed_floor_minor_units" => existing.executed_minor_units
        )
      )

      events = [event]
      if leader_changed
        events << standing_bid_event(
          command,
          aggregate_version,
          standing_minor_units: state.standing_minor_units,
          next_required_minor_units: state.next_required_minor_units,
          leader_changed: true,
          reserve_status: state.reserve_status
        )
      end
      if closes_at != state.closes_at
        events << closing_time_event(command, aggregate_version, closes_at: closes_at)
      end
      Decision.accepted(events)
    end

    def build_reserve_change_decision(state, command, new_reserve, effective_at)
      aggregate_version = next_aggregate_version(state)
      reserve_history = state.reserve_history.dup
      reserve_history << {
        "old_reserve_minor_units" => state.reserve_minor_units,
        "new_reserve_minor_units" => new_reserve,
        "priority" => aggregate_version
      }.freeze
      leader = state.position_for(state.leader_id)
      reserve_status = reserve_status_for(leader&.to_h, new_reserve)
      transition = Event.new(
        type: "reserve_changed",
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at,
          reserve_status: reserve_status,
          reserve_minor_units: new_reserve,
          reserve_history: reserve_history
        ).merge(
          "operator_id" => command.fetch("operator_id"),
          "reason" => command.fetch("reason"),
          "old_reserve_minor_units" => state.reserve_minor_units,
          "new_reserve_minor_units" => new_reserve
        )
      )

      events = [transition]
      if reserve_status != state.reserve_status
        events << Event.new(
          type: "reserve_status_changed",
          visibility: :public,
          data: {
            "command_id" => command.fetch("command_id"),
            "aggregate_version" => aggregate_version,
            "reserve_status" => reserve_status
          }
        )
      end

      Decision.accepted(events)
    end

    def build_closing_time_change_decision(state, command, new_closes_at, effective_at)
      aggregate_version = next_aggregate_version(state)
      old_closes_at = state.closes_at
      transition = Event.new(
        type: "closing_time_changed",
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at,
          closes_at: new_closes_at
        ).merge(
          "operator_id" => command.fetch("operator_id"),
          "reason" => command.fetch("reason"),
          "old_closes_at" => Timestamp.dump(old_closes_at)
        )
      )
      public_event = closing_time_event(
        command,
        aggregate_version,
        closes_at: new_closes_at,
        old_closes_at: old_closes_at
      )

      Decision.accepted([transition, public_event])
    end

    def build_closing_decision(state, command, effective_at)
      aggregate_version = next_aggregate_version(state)
      result = closing_result(state)
      winner_id = result == "sold" ? state.leader_id : nil
      winning_minor_units = result == "sold" ? state.standing_minor_units : nil
      transition = Event.new(
        type: "bidding_closed",
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at
        ).merge(
          "result" => result,
          "status" => "closed",
          "winner_id" => winner_id,
          "winning_minor_units" => winning_minor_units
        )
      )
      public_data = {
        "command_id" => command.fetch("command_id"),
        "aggregate_version" => aggregate_version,
        "result" => result
      }
      case result
      when "sold"
        public_data["winning_minor_units"] = winning_minor_units
      when "no_sale"
        public_data["standing_minor_units"] = state.standing_minor_units
      end
      public_event = Event.new(
        type: "bidding_closed",
        visibility: :public,
        data: public_data
      )

      Decision.accepted([transition, public_event])
    end

    def build_void_decision(state, command, target, effective_at)
      aggregate_version = next_aggregate_version(state)
      voided_bid_ids = [*state.voided_bid_ids, command.fetch("bid_id")]
      recomputed = replay_authorizations(
        state.authorization_history,
        voided_bid_ids,
        state.reserve_history
      )
      public_result_changed = recomputed.fetch("standing_minor_units") != state.standing_minor_units ||
        recomputed.fetch("leader_id") != state.leader_id
      closes_at = if configuration.extension&.fetch("extend_on_void", false)
        extended_closing_time(state, effective_at, public_result_changed)
      else
        state.closes_at
      end
      return reject(command.fetch("command_id"), "invalid_closing_time") unless closes_at

      common_data = {
        "command_id" => command.fetch("command_id"),
        "aggregate_version" => aggregate_version
      }

      events = [Event.new(
        type: "bid_voided",
        visibility: :privileged,
        data: transition_snapshot(
          state,
          command,
          aggregate_version,
          effective_at: effective_at,
          leader_id: recomputed.fetch("leader_id"),
          standing_minor_units: recomputed.fetch("standing_minor_units"),
          next_required_minor_units: recomputed.fetch("next_required_minor_units"),
          reserve_status: recomputed.fetch("reserve_status"),
          closes_at: closes_at,
          positions: recomputed.fetch("positions"),
          voided_bid_ids: voided_bid_ids
        ).merge(
          "bid_id" => command.fetch("bid_id"),
          "bidder_id" => target.fetch("bidder_id"),
          "operator_id" => command.fetch("operator_id"),
          "reason" => command.fetch("reason"),
          "notification_policy" => command.fetch("notification_policy")
        )
      )]

      executed_amount_changes(state, recomputed).each do |change|
        events << Event.new(
          type: "executed_amount_changed",
          visibility: :privileged,
          data: common_data.merge(change)
        )
      end

      if public_state_changed?(state, recomputed)
        events << standing_bid_event(
          command,
          aggregate_version,
          standing_minor_units: recomputed.fetch("standing_minor_units"),
          next_required_minor_units: recomputed.fetch("next_required_minor_units"),
          leader_changed: state.leader_id != recomputed.fetch("leader_id"),
          reserve_status: recomputed.fetch("reserve_status")
        )
      end

      if closes_at != state.closes_at
        events << closing_time_event(command, aggregate_version, closes_at: closes_at)
      end

      events << Event.new(
        type: "notification_requested",
        visibility: :privileged,
        data: common_data.merge(
          "bid_id" => command.fetch("bid_id"),
          "reason" => command.fetch("reason"),
          "policy" => command.fetch("notification_policy"),
          "bidder_ids" => notification_recipients(
            state,
            recomputed,
            target,
            command.fetch("notification_policy")
          )
        )
      )

      Decision.accepted(events)
    end

    def replay_authorizations(history, voided_bid_ids, reserve_history)
      positions = {}
      reserve_minor_units = configuration.reserve_minor_units
      snapshot = empty_pricing_snapshot(reserve_minor_units)
      actions = [
        *history,
        *reserve_history.map { |entry| entry.merge("type" => "reserve_changed") }
      ].sort_by { |entry| entry.fetch("priority") }

      actions.each do |entry|
        if entry.fetch("type") == "reserve_changed"
          reserve_minor_units = entry.fetch("new_reserve_minor_units")
          snapshot["reserve_status"] = if snapshot.fetch("leader_id")
            reserve_status_for(positions.fetch(snapshot.fetch("leader_id")), reserve_minor_units)
          else
            empty_pricing_snapshot(reserve_minor_units).fetch("reserve_status")
          end
          next
        end

        bidder_id = entry.fetch("bidder_id")
        maximum = entry.fetch("maximum_minor_units")
        if entry.fetch("type") == "place_bid"
          next if voided_bid_ids.include?(entry.fetch("bid_id"))

          executable = configuration.bid_ladder.floor(maximum)
          # A bid whose maximum floors below the opening rung has zero
          # executable authority and cannot stand on replay.
          next if executable < configuration.opening_minor_units

          existing = positions[bidder_id]
          # A later bid can sit below this bidder's executed amount in the
          # replayed order. Like a reduction, it cannot cross that floor.
          next if existing && maximum < existing.fetch("executed_minor_units")

          positions[bidder_id] = {
            "maximum_minor_units" => maximum,
            "executable_maximum_minor_units" => executable,
            "priority" => position_priority(existing, maximum, entry.fetch("priority")),
            "executed_minor_units" => existing&.fetch("executed_minor_units") || 0
          }
          unless existing && existing.fetch("executable_maximum_minor_units") == executable
            snapshot = price_positions(positions, reserve_minor_units, bidder_id, snapshot)
          end
          apply_executions!(positions, snapshot)
        else
          existing = positions[bidder_id]
          next unless existing
          next unless maximum < existing.fetch("maximum_minor_units")
          next unless maximum >= existing.fetch("executed_minor_units")

          existing["priority"] = position_priority(existing, maximum, entry.fetch("priority"))
          existing["maximum_minor_units"] = maximum
          existing["executable_maximum_minor_units"] = configuration.bid_ladder.floor(maximum)
          snapshot["leader_id"] = positions.min_by { |id, position| leader_key(id, position) }.first
        end
      end

      snapshot.merge("positions" => positions)
    end

    def price_positions(positions, reserve_minor_units, bidder_id, previous)
      ranked = positions.sort_by { |id, position| leader_key(id, position) }
      leader_id = ranked.fetch(0).first
      standing = standing_after_bid(ranked, reserve_minor_units, bidder_id,
        previous.fetch("leader_id"), previous.fetch("standing_minor_units"))
      standing = [
        standing,
        positions.fetch(leader_id).fetch("executed_minor_units")
      ].max
      {
        "leader_id" => leader_id,
        "standing_minor_units" => standing,
        "next_required_minor_units" => next_required_for(standing),
        "reserve_status" => reserve_status_for(ranked.fetch(0).last, reserve_minor_units)
      }
    end

    # Increasing future authority does not execute more competitive bidding.
    # An unmet reserve can still consume that authority up to the reserve.
    def standing_after_bid(ranked, reserve_minor_units, bidder_id, previous_leader, previous_standing)
      return standing_amount(ranked, reserve_minor_units) unless bidder_id == previous_leader &&
        ranked.first.first == previous_leader

      reserve_pressure = reserve_minor_units ?
        [ranked.first.last.fetch("executable_maximum_minor_units"),
          configuration.bid_ladder.ceiling(reserve_minor_units) || Money::MAX_MINOR_UNITS].min : 0
      [previous_standing, reserve_pressure].max
    end

    def empty_pricing_snapshot(reserve_minor_units)
      {
        "leader_id" => nil,
        "standing_minor_units" => nil,
        "next_required_minor_units" => configuration.opening_minor_units,
        "reserve_status" => reserve_minor_units ? "reserve_not_met" : nil
      }
    end

    def apply_executions!(positions, snapshot)
      leader_id = snapshot.fetch("leader_id")
      standing = snapshot.fetch("standing_minor_units")
      positions.each do |id, position|
        executed = id == leader_id ? standing : position.fetch("executable_maximum_minor_units")
        position["executed_minor_units"] = [
          position.fetch("executed_minor_units"),
          executed
        ].max
      end
    end

    def executed_amount_changes(state, recomputed)
      recomputed.fetch("positions").keys.sort.filter_map do |bidder_id|
        old_position = state.position_for(bidder_id)
        new_amount = recomputed.fetch("positions").fetch(bidder_id).fetch("executed_minor_units")
        next unless old_position && old_position.executed_minor_units != new_amount

        {
          "bidder_id" => bidder_id,
          "old_minor_units" => old_position.executed_minor_units,
          "new_minor_units" => new_amount
        }
      end
    end

    def public_state_changed?(state, recomputed)
      state.standing_minor_units != recomputed.fetch("standing_minor_units") ||
        state.leader_id != recomputed.fetch("leader_id") ||
        state.reserve_status != recomputed.fetch("reserve_status")
    end

    def notification_recipients(state, recomputed, target, policy)
      case policy
      when "affected"
        bidders = [target.fetch("bidder_id")]
        if state.leader_id != recomputed.fetch("leader_id")
          bidders.concat([state.leader_id, recomputed.fetch("leader_id")])
        end
        bidders.compact.uniq.sort
      when "removed_bidder"
        [target.fetch("bidder_id")]
      when "all_bidders"
        state.authorization_history.filter_map do |entry|
          entry.fetch("bidder_id") if entry.fetch("type") == "place_bid"
        end.uniq.sort
      when "none"
        []
      end
    end

    def authoritative_time(command)
      value = command["effective_at"]
      return nil if value.nil?

      Timestamp.parse(value)
    rescue ArgumentError
      nil
    end

    def reject_for_timing(state, command_id, effective_at, bidder: false)
      return reject(command_id, "invalid_command") unless effective_at
      if bidder && effective_at < state.opens_at
        return reject(command_id, "bidding_not_open")
      end
      return reject(command_id, "bidding_closed") if effective_at >= state.closes_at

      nil
    end

    def time_regressed?(state, effective_at)
      return false unless effective_at && state.last_effective_at

      effective_at < state.last_effective_at
    end

    def extended_closing_time(state, effective_at, public_result_changed)
      return state.closes_at unless configuration.extension
      return state.closes_at unless public_result_changed && effective_at

      trigger_window = configuration.extension.fetch("trigger_window_seconds")
      return state.closes_at if effective_at < state.closes_at - trigger_window

      # An extension may only push closing later. A duration shorter than the
      # remaining time must never pull the close forward.
      candidate = [state.closes_at, effective_at + configuration.extension.fetch("duration_seconds")].max
      Timestamp.parse(candidate)
    rescue ArgumentError, RangeError
      nil
    end

    # The next required amount saturates at the interoperable bound so that
    # no derived amount ever exceeds what a maximum may carry.
    def position_priority(existing, maximum, sequence)
      if existing && existing.fetch("executable_maximum_minor_units") == configuration.bid_ladder.floor(maximum)
        existing.fetch("priority")
      else
        sequence
      end
    end

    def maximum_notice(maximum)
      executable = configuration.bid_ladder.floor(maximum)
      return nil if maximum == executable

      following = configuration.bid_ladder.above(executable)
      format_amount = lambda do |amount|
        if TWO_DECIMAL_CURRENCIES.include?(configuration.currency)
          "#{configuration.currency} #{amount / 100}.#{(amount % 100).to_s.rjust(2, '0')}"
        else
          "#{amount} minor units (#{configuration.currency})"
        end
      end
      message = "Your maximum of #{format_amount.call(maximum)} is accepted. Under this item's bid increments, we can bid up to #{format_amount.call(executable)} for you."
      message += " The next available amount is #{format_amount.call(following)}." if following
      {"code" => "maximum_not_fully_executable", "currency" => configuration.currency,
       "entered_maximum_minor_units" => maximum, "executable_maximum_minor_units" => executable,
       "next_ladder_minor_units" => following, "message" => message}
    end

    def next_required_for(standing)
      configuration.bid_ladder.above(standing) || standing
    end

    def standing_amount(ranked, reserve_minor_units)
      leader = ranked.fetch(0).last
      competitive = if ranked.one?
        configuration.opening_minor_units
      else
        runner_up = ranked.fetch(1).last
        configuration.bid_ladder.above(runner_up.fetch("executable_maximum_minor_units")) ||
          runner_up.fetch("executable_maximum_minor_units")
      end
      reserve_pressure = if reserve_minor_units
        [leader.fetch("executable_maximum_minor_units"),
          configuration.bid_ladder.ceiling(reserve_minor_units) || Money::MAX_MINOR_UNITS].min
      else
        configuration.opening_minor_units
      end
      [
        leader.fetch("executable_maximum_minor_units"),
        [configuration.opening_minor_units, competitive, reserve_pressure].max
      ].min
    end

    def reserve_status_for(leader, reserve_minor_units)
      return nil unless reserve_minor_units
      return "reserve_not_met" unless leader

      if leader.fetch("executable_maximum_minor_units") >= reserve_minor_units
        "reserve_met"
      else
        "reserve_not_met"
      end
    end

    def reject(command_id, reason, **fields)
      sanitized_id = valid_command_id?(command_id) ? command_id : nil
      Decision.rejected(command_id: sanitized_id, reason: reason, **fields)
    end

    def valid_command_id?(value)
      present_string?(value) && value.length <= MAX_IDENTIFIER_LENGTH
    end

    def present_string?(value)
      value.is_a?(String) && !value.empty?
    end

    def next_aggregate_version(state)
      next_version = state.version + 1
      raise InvalidState, "aggregate version exhausted" if next_version > MAX_SAFE_INTEGER

      next_version
    end

    def leader_key(id, position)
      [-position.fetch("executable_maximum_minor_units"), position.fetch("priority"), id]
    end

    def transition_snapshot(state, command, aggregate_version, effective_at:,
      leader_id: state.leader_id,
      standing_minor_units: state.standing_minor_units,
      next_required_minor_units: state.next_required_minor_units,
      reserve_status: state.reserve_status,
      reserve_minor_units: state.reserve_minor_units,
      closes_at: state.closes_at,
      positions: state.positions.transform_values(&:to_h),
      authorization_history: state.authorization_history,
      reserve_history: state.reserve_history,
      voided_bid_ids: state.voided_bid_ids)
      {
        "command_id" => command.fetch("command_id"),
        "aggregate_version" => aggregate_version,
        "leader_id" => leader_id,
        "standing_minor_units" => standing_minor_units,
        "next_required_minor_units" => next_required_minor_units,
        "reserve_status" => reserve_status,
        "reserve_minor_units" => reserve_minor_units,
        "effective_at" => Timestamp.dump(effective_at),
        "closes_at" => Timestamp.dump(closes_at),
        "positions" => positions,
        "authorization_history" => authorization_history,
        "reserve_history" => reserve_history,
        "voided_bid_ids" => voided_bid_ids
      }
    end

    def standing_bid_event(command, aggregate_version, standing_minor_units:, next_required_minor_units:,
      leader_changed:, reserve_status:)
      public_data = {
        "command_id" => command.fetch("command_id"),
        "aggregate_version" => aggregate_version,
        "standing_minor_units" => standing_minor_units,
        "next_required_minor_units" => next_required_minor_units,
        "leader_changed" => leader_changed
      }
      public_data["reserve_status"] = reserve_status if reserve_status
      Event.new(type: "standing_bid_changed", visibility: :public, data: public_data)
    end

    def closing_time_event(command, aggregate_version, closes_at:, old_closes_at: nil)
      data = {
        "command_id" => command.fetch("command_id"),
        "aggregate_version" => aggregate_version,
        "closes_at" => Timestamp.dump(closes_at)
      }
      data["old_closes_at"] = Timestamp.dump(old_closes_at) if old_closes_at
      Event.new(type: "closing_time_changed", visibility: :public, data: data)
    end

    def validate_transition_time!(state, transition)
      effective_at = Timestamp.parse(transition.data.fetch("effective_at"))
      if state.last_effective_at && effective_at < state.last_effective_at
        raise InvalidState, "transition effective_at precedes state last_effective_at"
      end
    rescue ArgumentError, KeyError
      raise InvalidState, "transition effective_at is invalid"
    end

    def valid_operator_command?(command)
      present_string?(command["operator_id"]) && present_string?(command["reason"])
    end

    def reserve_increase?(old_reserve, new_reserve)
      return false if new_reserve.nil?
      return true if old_reserve.nil?

      new_reserve > old_reserve
    end

    def closing_result(state)
      return "no_bid" unless state.leader_id
      return "no_sale" if state.reserve_status == "reserve_not_met"

      "sold"
    end

    def validate_transition_history!(state, transition, aggregate_version)
      case transition.type
      when "reserve_changed"
        unless transition.data.fetch("old_reserve_minor_units") == state.reserve_minor_units
          raise InvalidState, "reserve change does not start from current reserve"
        end
        history = transition.data.fetch("reserve_history")
        unless history.length == state.reserve_history.length + 1
          raise InvalidState, "reserve change must append one history entry"
        end
        latest = history.last
        unless latest.fetch("priority") == aggregate_version &&
            latest.fetch("old_reserve_minor_units") == state.reserve_minor_units &&
            latest.fetch("new_reserve_minor_units") ==
              transition.data.fetch("new_reserve_minor_units")
          raise InvalidState, "reserve change history does not match transition"
        end
      when "closing_time_changed"
        unless transition.data.fetch("old_closes_at") == Timestamp.dump(state.closes_at)
          raise InvalidState, "closing-time change does not start from current close"
        end
      when "bidding_closed"
        validate_closing_transition!(state, transition)
      end
    end

    def validate_closing_transition!(state, transition)
      effective_at = Timestamp.parse(transition.data.fetch("effective_at"))
      if effective_at < state.closes_at
        raise InvalidState, "closing transition precedes current close"
      end

      expected_result = closing_result(state)
      expected_winner = expected_result == "sold" ? state.leader_id : nil
      expected_winning_amount = expected_result == "sold" ? state.standing_minor_units : nil
      expected_snapshot = {
        "leader_id" => state.leader_id,
        "standing_minor_units" => state.standing_minor_units,
        "next_required_minor_units" => state.next_required_minor_units,
        "reserve_status" => state.reserve_status,
        "reserve_minor_units" => state.reserve_minor_units,
        "closes_at" => Timestamp.dump(state.closes_at),
        "positions" => state.positions.transform_values(&:to_h),
        "authorization_history" => state.authorization_history,
        "reserve_history" => state.reserve_history,
        "voided_bid_ids" => state.voided_bid_ids,
        "status" => "closed",
        "result" => expected_result,
        "winner_id" => expected_winner,
        "winning_minor_units" => expected_winning_amount
      }
      snapshot_matches = expected_snapshot.all? do |key, expected|
        transition.data.fetch(key) == expected
      end
      raise InvalidState, "closing transition does not match current state" unless snapshot_matches
    rescue ArgumentError, KeyError
      raise InvalidState, "closing transition is invalid"
    end
  end
end
