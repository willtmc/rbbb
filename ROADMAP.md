# Roadmap

The roadmap describes intent, not a release promise.

## Phase 0: foundations

- Establish governance, security, contribution, and clean-room rules.
- Define the specification, RFC, and conformance formats.
- Agree on core terminology and trust boundaries.
- Record the first normative decisions through RFCs.

## Phase 1: timed online proxy bidding

Current checkpoint: the pure Ruby engine passes every RFC 0001 and RFC 0005
conformance scenario, and the `0.2` fixed-ladder engine is used in production
for live timed online auctions. The legacy `0.1.0.pre.3` gem is published on
RubyGems.org and GitHub Releases; a published `0.2`+ gem and a 1.0 schema
compatibility decision remain before Phase 1 is complete.

- Specify command ordering, increments, maximum bids, ties, reserves, opening,
  closing, and extensions.
- Build a deterministic pure-Ruby engine against the conformance suite.
- Define stable command, event, state, and rejection schemas.
- Publish the package-verified Ruby evaluation gem through a maintainer-approved
  registry release.

## Phase 2: reference service

- Build an API-only Ruby service with PostgreSQL as the authority.
- Add idempotent commands, transactional projections, subscriptions, audit
  queries, authentication boundaries, metrics, and incident tooling.
- Run replay, property, load, failure, and security tests.

## Phase 3: production operation

Current checkpoint: the `0.2` Ruby reference engine is in production use for
live timed online auctions.

- Shadow a production auction system without writing bids.
- Compare every decision and investigate every divergence.
- Run live auctions with RBBB as the authoritative bidding engine.
- Publish operational findings without private or proprietary data.

## Later RFCs

Quantity, choice, multi-parcel bidding, additional
auctioneer overrides, and other formats remain out of scope until their
semantics are specified and tested.

Optional closing-schedule extensions are accepted and implemented in source
(unreleased):

- [RFC 0002: Initial closing schedule planning](rfcs/0002-initial-closing-schedules.md)
  (minute batches and nonconsecutive initial group planning);
- [RFC 0003: Fixed-membership shared closing clock](rfcs/0003-shared-closing-clock.md)
  (shared quiet-period clock component for fixed groups); and
- [RFC 0004: Flexible live scheduling and closing groups](rfcs/0004-flexible-live-scheduling.md),
  accepted on 2026-09-24 (mutable group membership and explicit earlier/later
  deadlines during bidding, with atomic ordering, auditable operator actions, a
  host-set minimum shortening lead, and leader-change extensions). The bounded
  reference coordinator and its durable host/snapshot recovery examples are
  implemented; see the [acceptance and integration evidence](docs/live-scheduling-implementation.md).
  A published `0.2`+ gem release and 1.0 schema stabilization remain future work.

[RFC 0005: Fixed bid ladder with arbitrary maximum authority](rfcs/0005-fixed-bid-ladder.md)
was accepted on 2026-10-23 (`0.2.0-draft`, implemented in source), superseding
the v0.1 short-increment and raw-maximum tie rules. All executed bids now follow
the fixed published ladder with no cut bids, while odd entered maxima retain
their full authorization and emit a private nonblocking notice. The v0.1
baseline remains pinned for historical auctions and replays.
