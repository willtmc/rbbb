# R Triple B

Current pricing: [fixed bid ladder, odd maxima and no cut bids](specification/fixed-bid-ladder.md) (0.2.0-draft).

**A deterministic, auditable auction bidding engine.**

> [!NOTE]
> RBBB is used in production for live timed online auctions. The specification
> and Ruby gem are still pre-1.0 (`0.2.0-draft` / `0.2.0.pre.1`), so breaking
> changes may still occur between minor versions; embedding applications remain
> responsible for persistence, authentication, concurrency, and operations.

R Triple B is an open-source project for specifying and implementing auction
bidding behavior. The project separates the behavior of the standard from the
language used by any one implementation:

1. a language-neutral specification;
2. a language-neutral conformance suite; and
3. a production-quality Ruby reference implementation.

The first milestone is deliberately narrow: deterministic, timed online proxy
bidding with a complete audit trail. Future auction formats will be proposed
through RFCs rather than added as customer-specific hooks.

## Why this project exists

Auction behavior is full of deceptively important edge cases. When two systems
receive the same ordered commands under the same configuration, they should
reach the same result and explain why. RBBB aims to make those rules explicit,
portable, testable, and open to domain experts—not merely buried in one
application's code.

## Project shape

```text
specification/   Language-neutral concepts, schemas, and API contracts
conformance/     Portable behavior scenarios for every compliant engine
ruby/engine/     Pure-Ruby reference implementation
examples/        Synthetic host, admission, reader, and consumer examples
rfcs/            Proposed changes to normative auction behavior
docs/            Architecture, terminology, and design decisions
```

The reference implementation exposes a pure decision boundary:

```ruby
decision = engine.decide(current_state, command)
new_state = engine.apply(current_state, decision.events)
```

Rails, PostgreSQL, HTTP, and real-time delivery may surround that core, but
framework and persistence concerns do not belong inside the auction rules.

## Current status

RBBB is used in production for live timed online auctions.

RFC 0001 defines timed online proxy bidding; RFC 0005 replaces its pricing and
tie rules with the fixed ladder. Both are backed by the language-neutral
conformance suite, and the Ruby reference engine passes every timed-proxy
scenario in that suite. The optional RFC 0004 linked soft-close reference
implementation is also complete in source, including durable host and
authorized snapshot-recovery examples; see its
[integration and acceptance guide](docs/live-scheduling-implementation.md).

RBBB is a pure decision engine, not a hosted service—embedding applications
provide persistence, HTTP/real-time transport, authentication, and operations.
The matching command, event, rejection, configuration, and state schemas are
still pre-1.0 (`0.2.0-draft`, marked `experimental`) rather than a 1.0
compatibility promise, so anything marked `draft` may still change before the
first stable release.

See [ROADMAP.md](ROADMAP.md), [docs/architecture.md](docs/architecture.md), and
[specification/README.md](specification/README.md) for the planned path.

## Using the Ruby gem

The reference engine is packaged as the pre-1.0 `rbbb` gem. Current production
deployments pin a reviewed source commit on the `0.2` fixed-ladder line (not
yet published to RubyGems.org), or build the gem from source:

```sh
cd ruby/engine
bundle exec rake package:verify
gem build rbbb.gemspec
gem install ./rbbb-0.2.0.pre.1.gem
```

A legacy `0.1` prerelease build (predating the fixed ladder and live scheduling
coordinator) is also published on RubyGems.org:

```sh
gem install rbbb --version 0.1.0.pre.3
```

The `rbbb` gem itself has zero runtime dependencies. Running `bundle install`
in `ruby/engine` installs `sqlite3` as a development dependency so you can run
the durable host examples and their tests.

The `rbbb` gem is a pure decision engine, not a hosted service; embedding
applications provide their own persistence, authentication, transport, and
operational controls. See the [Ruby engine guide](ruby/engine/README.md) for
installation and usage, or the
[GitHub releases](https://github.com/willtmc/rbbb/releases) for downloadable
artifacts and checksums.

## Contributing

Auctioneers, software operators, designers, security researchers, and
developers are all invited to contribute. A real-world edge case expressed as
a provenance-safe conformance scenario can be as valuable as code.

Before contributing, read [CONTRIBUTING.md](CONTRIBUTING.md). Normative rule
changes use the [RFC process](rfcs/README.md). Security issues should be
reported privately as described in [SECURITY.md](SECURITY.md).
General support expectations are in [SUPPORT.md](SUPPORT.md).

## License

RBBB is available under the [MIT License](LICENSE). The specification,
conformance materials, reference implementation, examples, and associated
documentation in this repository use the same license unless a file says
otherwise.

## Fixed bid ladder (0.2)

Odd maxima are retained, but only published ladder amounts can execute. There
are no cut bids. Run `ruby -I ruby/engine/lib examples/fixed_bid_ladder.rb` to see
the bidder notice. [RFC 0005](rfcs/0005-fixed-bid-ladder.md) defines the accepted
change and [the contract](specification/fixed-bid-ladder.md) defines its boundaries.
The `0.2` line is incompatible with the `0.1` baseline. The preserved `0.1` baseline is commit
`636ca5f104a64bb947c6cc77539d0066a5b559db`; its source tree equals the earlier
validation pin `cc1bc909c2390ea95811f4042ea7f54541e15edd`. Keep old auctions and
replays pinned to that engine; do not restore their snapshots into 0.2.
