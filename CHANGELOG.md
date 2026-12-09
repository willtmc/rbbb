# Changelog

All notable changes will be documented here.

The project intends to follow Semantic Versioning once it begins publishing
versioned artifacts.

## Unreleased

## 0.2.1 — 2026-12-08

Patch release for the `0.2.0-draft` Ruby reference engine.

- Fix operator void replay when an authorization history contains a `place_bid`
  entry whose fixed-ladder executable maximum falls below
  `opening_minor_units` (`#70`). `Engine#replay_authorizations` now skips
  sub-opening entries instead of inserting zero-executable positions that caused
  ladder state validation to fail when voiding the leader.

## 0.2.0 — 2026-12-06

First `0.2` release (`0.2.0-draft` specification, incompatible with `0.1.0-draft`),
reflecting production use of the Ruby reference engine for live timed online
auctions. Keep historical `0.1` auctions and replays pinned to the `0.1`
baseline (`636ca5f104a64bb947c6cc77539d0066a5b559db`).

- Add the RFC 0002 initial closing schedule planner (`#36`): minute batches,
  arbitrary group membership, latest-member defaults, and explicit initial
  overrides. This does not add live group coordination or change baseline bids.
- Add the RFC 0003 fixed-membership shared closing-clock component (`#37`) and
  process-local / SQLite durable shared-group host examples with retry receipts
  and atomic group closing (`#38`, `#39`, `#40`). New qualifying bids extend
  all members; leader proxy adjustments do not.
- Accept RFC 0004 (`#43`) and complete the optional linked soft-close reference
  coordinator (`#47`): live group/schedule edits, standalone registration,
  independent linked bidding and atomic closing, durable SQLite
  ordering/receipts/outbox, trusted admission, authorized snapshots, and atomic
  snapshot-first recovery. Reject wrong-route commands in pure scheduling
  entrypoints and refuse missing, reordered, or conflicting native records
  during complete-commit replay. Adds behavioral, resource, process-race,
  crash/restore, and installed-package coverage.
- Preserve competitive standing price when the leader raises a hidden maximum,
  including ordered reconstruction after a void (`#50`). Retain reserve
  pressure and exact-maximum tie priority when reducing back to the executed
  floor, add seven synthetic regression scenarios, clarify RFC 0001, and retain
  the post-close correction boundary.
- Clarify bidder revocation versus audited operator correction and add trusted
  admission regressions (`#51`): executed competition remains binding, operator
  identity cannot be spoofed, corrections require reasons, and post-close voids
  remain rejected. Historical partial removals must not imply full
  authorization voids.
- **Breaking (`0.2.0-draft`, RFC 0005, accepted 2026-10-23):** execute maxima
  on a fixed bid ladder (`#52`). Bidders may enter arbitrary maxima, but only
  published ladder rungs execute; there are no cut bids. Adds private
  nonblocking `maximum_not_fully_executable` bidder notices; unused remainders
  affect neither price nor priority. Reserves execute at the first eligible
  rung, positions carry executable maximum separately from entered authority,
  and corrections replay identical rules. Preserve 0.1 snapshots and the pinned
  baseline; no live migration is provided.
- Fix operator void reconstruction returning a `bid_voided` event that `apply`
  refused (`#57`). A later bid that falls below its bidder's executed amount in
  the reconstructed order now has no effect, as a reduction below it already
  had, so executed amounts stay within executable maxima. Records the
  2026-11-10 maintainer rulings in RFC 0001 (including host-derived operator
  warnings when a void leaves another bidder executed above their on-file
  maximum, and priority/leader replay semantics for multi-bidder histories with
  maximum reductions) and adds scenarios 041–043 plus a seeded property test
  and exhaustive short-history check.
- Add opt-in `extend_on_void` soft-close configuration (`#59`): when enabled,
  an audited pre-close void that changes the leader or standing price within
  the trigger window extends closing time, backed by fixture
  `usd-soft-close-extend-on-void` and scenario 044.
- Track durable public result delivery acknowledgments (`#41`): add restart-safe
  outbox stream identity and per-consumer delivery cursors in the SQLite
  shared-group host example for receiver deduplication.
- Reconcile docs/version metadata, remove empty placeholders, and harden CI and
  release workflows (`#62`).
- Harden `Engine#apply` and numeric bounds validation, fix timestamp year
  overflow handling, and improve engine developer-experience helpers (`#63`).
- Align privileged-event schema, fix conformance fixture and RFC drift, and
  tighten document validators (`#64`).
- Fix `LiveScheduling` projector/host bugs and eliminate history and coordinator
  allocation hotspots (`#65`).
- Update repository status, security, support, and packaging metadata to reflect
  live production use (`#68`).

## 0.1.0.pre.3 — 2026-09-02

Third experimental evaluation build. Engine behavior and the claimed
`0.1.0-draft` specification are unchanged from `0.1.0.pre.2`.

- Include the corrected rejected-command example in the packaged README.
- Keep public project status synchronized with all 30 RFC 0001 conformance
  scenarios without duplicating a fragile scenario count in overview prose.
- Point package documentation and source metadata at the immutable version tag.
- Add tag/version verification and tokenless RubyGems trusted publishing through
  a protected GitHub `release` environment.

## 0.1.0.pre.2 — 2026-09-02

Second experimental evaluation build. Adversarial review of the RFC 0001
engine fixed four timing and input-boundary defects, and follow-up work
closed the contract gaps that review surfaced. Specification target remains
`0.1.0-draft`; the aggregate and rejection contracts changed shape, so treat
this as incompatible with `0.1.0.pre.1`.

- Bootstrap project governance, specification, conformance, and Ruby reference
  implementation structure.
- Implement the first pure-Ruby RFC 0001 slice: exact money, configurable
  increments, opening bids, proxy competition, equal-maximum priority, short
  increments, and challenger validation.
- Implement confidential reserve pressure, reserve-met status, and real-bidder
  priority when a maximum equals reserve.
- Implement authoritative closing-time eligibility and configurable soft-close
  resets for public bid changes.
- Implement private maximum reductions constrained by each bidder's immutable
  executed floor and authoritative command order.
- Implement audited pre-close operator bid voiding with immutable authorization
  history, deterministic state recomputation, and notification intent.
- Implement audited operator closing-time and reserve changes, including
  post-bid restrictions and preservation of previously executed reserve
  pressure.
- Implement explicit ordered closing with terminal `sold`, `no_sale`, and
  `no_bid` outcomes and post-close mutation rejection.
- Complete the experimental RFC 0001 configuration, command, rejection, event,
  public-state, and privileged aggregate-state schema contract.
- Package the Ruby reference engine as the pre-stable `0.1.0.pre.1` evaluation
  gem with compatibility metadata and isolated artifact verification.
- Harden RFC 0001 timing: an extension can no longer move closing time earlier
  when the configured duration is shorter than the remaining time; bids and
  reductions before opening time are rejected as `bidding_not_open`; commands
  whose authoritative time regresses are rejected as
  `effective_at_out_of_order` (aggregate state now records
  `last_effective_at`); zone-less timestamps are invalid instead of being read
  in host-local time. Conformance scenarios 027–029 cover these rules.
- `Engine#apply` raises when handed the events of more than one command, and
  malformed increment tiers raise `InvalidConfiguration` instead of a raw
  comparison error.
- Add a seeded differential test that checks structural invariants and
  incremental-versus-replay pricing agreement across random command streams.
- Declare `executed_floor_minor_units` as the finite, reason-specific rejection
  field for `maximum_below_executed_amount`, replace the engine's open-ended
  rejection details with that explicit field, and make document validation
  reject undeclared or unscoped rejection keys.
- `State#to_h` is now the full privileged aggregate snapshot matching
  `aggregate.schema.json` (positions, histories, voided bid IDs, and closing
  facts included; the derived `leader_maximum_minor_units` and
  `leader_executed_minor_units` keys are gone, so read the leader's position
  instead). `State.from_h` and `State.from_transition` / `Engine#restore`
  rebuild a validated state from a snapshot or from one state-transition
  event, so a host can checkpoint without replaying from version 0.
- Add `State#public_view`, the public query projection matching
  `bidding-unit.schema.json`; it can never carry an identity, a maximum, the
  reserve amount, or audit history.
- Emit the constant `status: "rejected"` from the pure engine so its rejection
  is the complete schema-valid document rather than one the service adapter
  must finish, and assert `status` in every conformance rejection.
- `Engine#apply` now builds the next state with `State.from_transition`, so it
  is guaranteed to equal `Engine#restore` of the same event. Consequence: in an
  untimed configuration, a command without `effective_at` now clears
  `last_effective_at` instead of silently carrying the previous value forward,
  which the transition event never recorded.
- `Configuration` now requires `opens_at` and `closes_at`, matching the RFC
  0001 configuration and state schemas; a missing or null timestamp raises
  `InvalidConfiguration` instead of producing an untimed unit whose state
  views can never validate. RFC 0001 does not define untimed bidding units.
- `State` now requires `opens_at` and `closes_at` as well and always emits
  them from `to_h`; the engine drops the nil-timestamp guards that were
  unreachable once configuration and state are both timed.
- Bound every amount at 2^53 − 1 through shared `common/money.schema.json`
  definitions and fix authoritative timestamp precision at one millisecond
  through `common/timestamp.schema.json`, so double-precision and 64-bit
  implementations replay the same commands to the same result. The Ruby engine
  rejects amounts above the bound (`invalid_maximum`, `invalid_reserve`,
  `InvalidConfiguration`), saturates the next required amount at the bound, and
  rejects sub-millisecond timestamps. Conformance scenario 030 and a validator
  guard cover the new rules.
- Bound every remaining contract integer (`expected_version`,
  `aggregate_version`, `event_index`, state `version`, position `priority`,
  and extension `trigger_window_seconds`/`duration_seconds`) at 2^53 − 1
  through shared `common/integer.schema.json` definitions, extend the
  validator so any integer without a maximum at or below the bound fails, and
  make `RBBB::Configuration` raise `InvalidConfiguration` for extension
  seconds above the bound.
