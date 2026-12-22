# Conformance suite

Conformance scenarios are executable policy. They allow independent
implementations to prove that the same ordered inputs produce the same
observable outcome.

**Using Python, Node.js, Go, PHP, or another language?** Start with the
[Language-Neutral JSON Conformance & Integration Quickstart](QUICKSTART.md)
and the zero-dependency runner [`run.rb`](run.rb):

```sh
# Test any stdin/stdout JSON engine against all 44 timed-proxy scenarios
ruby conformance/run.rb -- python3 path/to/your_adapter.py

# Or export all resolved scenarios as a single JSON file
ruby conformance/run.rb --dump-json > rbbb-conformance.json
```

The suite targets the draft specification. Scenarios governed by an accepted
RFC define the required outcomes for that draft capability.

Configuration shared by scenarios lives in `fixtures/`. A scenario references
a fixture by its filename without `.yaml`, for example:

```yaml
configuration: {fixture: usd-standard}
```

## Scenario structure

Each YAML scenario will contain:

- a unique name and specification version;
- references to the accepted RFCs it exercises;
- explicit configuration and starting state;
- an ordered command sequence; and
- expected public events, privileged events, rejections, and final state.

Private facts must be separated from public expectations so a passing engine
cannot accidentally prove correctness by leaking maximum bids.

Scenario IDs and values must be synthetic. Do not transcribe production
payloads or reproduce a proprietary platform's fixtures.

## Compatibility claims

An implementation will report the exact specification and conformance-suite
versions it passes. Selective claims must enumerate unsupported capabilities;
“RBBB compatible” by itself will not be sufficient.
