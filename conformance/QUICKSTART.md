# Language-Neutral JSON Conformance & Integration Quickstart

Most auction platforms are built in Python, Node.js, Go, PHP, Java, or C#, not Ruby. RBBB's specification (`0.2.0-draft`) and conformance suite are language-neutral — Ruby is the reference implementation, not a requirement.

This guide covers the two ways a non-Ruby team can use RBBB today:

1. **Test your own bidding engine** against all 44 timed-proxy conformance scenarios over stdin/stdout JSON (or a single exported JSON bundle).
2. **Call the RBBB reference engine directly** from Python, Node.js, Go, or PHP via a zero-dependency JSON stdin/stdout worker or localhost HTTP sidecar.

> [!NOTE]
> The specification and reference gem are pre-1.0 (`0.2.0-draft` / `0.2.1`). Breaking changes may still occur between minor versions, and the wrappers in `examples/` are stateless evaluation/sidecar boundaries — your application still owns persistence, authentication, concurrency control, and operations.

---

## Path 1: Run the conformance suite against your own engine

`conformance/run.rb` uses only Ruby's standard library (no gems, no `-I` flags). It resolves every YAML fixture in `conformance/fixtures/` and streams all 44 scenarios in `conformance/scenarios/timed-proxy/` to any executable over newline-delimited JSON (NDJSON).

### 1. Verify the runner works

Run the suite against the bundled reference bridge first:

```sh
ruby conformance/run.rb -- ruby -I ruby/engine/lib examples/json_stdio_engine.rb
```

Expected output:

```text
RBBB timed-proxy conformance (spec 0.2.0-draft): 44/44 passed, 0 failed
```

Pass `--verbose` to list every scenario, or `--filter 038` to run a single scenario while debugging.

### 2. Implement the NDJSON adapter contract

Your adapter reads one JSON object per line from `stdin`, evaluates the ordered commands from a fresh bidding unit with the given configuration, and writes one JSON object per line to `stdout` (flushing after every line) until EOF.

**Request line (`stdin`):**

```json
{
  "op": "run_scenario",
  "scenario": "001-first-maximum-opens-at-opening",
  "configuration": {
    "currency": "USD",
    "opening_minor_units": 10000,
    "reserve_minor_units": null,
    "increments": [{ "from_minor_units": 0, "amount_minor_units": 1000 }],
    "opens_at": "2026-09-01T12:00:00Z",
    "closes_at": "2026-09-01T13:00:00Z",
    "extension": null
  },
  "commands": [
    {
      "command_id": "command-1",
      "type": "place_bid",
      "bidder_id": "bidder-a",
      "maximum_minor_units": 50000,
      "effective_at": "2026-09-01T12:10:00Z"
    }
  ]
}
```

**Response line (`stdout`):**

```json
{
  "public_events": [
    {
      "type": "standing_bid_changed",
      "standing_minor_units": 10000,
      "next_required_minor_units": 11000
    }
  ],
  "privileged_events": [
    {
      "type": "maximum_accepted",
      "bidder_id": "bidder-a",
      "maximum_minor_units": 50000,
      "executed_minor_units": 10000
    }
  ],
  "rejections": [],
  "final_state": {
    "leader_id": "bidder-a",
    "standing_minor_units": 10000,
    "next_required_minor_units": 11000
  },
  "public_state": {
    "standing_minor_units": 10000,
    "next_required_minor_units": 11000
  }
}
```

**What `conformance/run.rb` checks on every scenario:**

- **`public_events`**: exact count and recursive subset match against `expected.public_events`.
- **`privileged_events`**: when `expected.privileged_events` is present, your `privileged_events` array is filtered to the event `type`s listed in `expected.privileged_events`, then checked for exact count and recursive subset match.
- **`rejections`**: exact count and recursive subset match against `expected.rejections` (defaults to `[]`). Rejected commands must not mutate state and must return `{"command_id": ..., "status": "rejected", "reason": ...}` (plus `executed_floor_minor_units` for `maximum_below_executed_amount`).
- **`final_state`**: recursive subset match against `expected.final_state`.
- **Public privacy check**: `public_events` and optional `public_state` must never contain privileged keys (`maximum*`, `reserve_minor_units`, `operator_id`, `reason`, `bidder_id`, `leader_id`, `winner_id`, `bid_id`, `bidder_notice`, `positions`, `executed_minor_units`, `authorization_history`, `reserve_history`, `voided_bid_ids`).

### 3. Minimal adapter skeletons

Run any of these with `ruby conformance/run.rb -- <command>`:

**Python (`python3 adapter.py`):**

```python
import json, sys

for line in sys.stdin:
    if not line.strip():
        continue
    req = json.loads(line)
    # Replace with your bidding engine:
    result = run_your_engine(req["configuration"], req["commands"])
    sys.stdout.write(json.dumps(result) + "\n")
    sys.stdout.flush()
```

**Node.js (`node adapter.mjs`):**

```javascript
import readline from "node:readline";

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
for await (const line of rl) {
  if (!line.trim()) continue;
  const req = JSON.parse(line);
  // Replace with your bidding engine:
  const result = runYourEngine(req.configuration, req.commands);
  process.stdout.write(JSON.stringify(result) + "\n");
}
```

**Go (`go run ./cmd/rbbb-adapter`):**

```go
scanner := bufio.NewScanner(os.Stdin)
scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
enc := json.NewEncoder(os.Stdout)

for scanner.Scan() {
    var req ScenarioRequest
    if err := json.Unmarshal(scanner.Bytes(), &req); err != nil {
        log.Fatal(err)
    }
    res := runYourEngine(req.Configuration, req.Commands)
    if err := enc.Encode(res); err != nil {
        log.Fatal(err)
    }
}
```

**PHP (`php adapter.php`):**

```php
<?php
while (($line = fgets(STDIN)) !== false) {
    if (trim($line) === '') {
        continue;
    }
    $req = json_decode($line, true, 512, JSON_THROW_ON_ERROR);
    // Replace with your bidding engine:
    $result = run_your_engine($req['configuration'], $req['commands']);
    fwrite(STDOUT, json_encode($result, JSON_THROW_ON_ERROR) . "\n");
    fflush(STDOUT);
}
```

### 4. Exporting pure JSON (no Ruby in your CI)

If you want to run conformance assertions natively inside `pytest`, `jest`, `go test`, or `PHPUnit` without installing Ruby in CI, export all 44 scenarios with resolved fixtures into a single JSON file:

```sh
ruby conformance/run.rb --dump-json > rbbb-conformance.json
```

The optional scheduling suites are already plain JSON files you can load directly:

- `conformance/initial-scheduling/*.json` — RFC 0002 initial closing schedule vectors
- `conformance/shared-closing-clock/*.json` — RFC 0003 / RFC 0004 shared closing clock vectors

See [`specification/contract.md`](../specification/contract.md) for cross-language rules on integer minor units, the `2^53 - 1` safe integer bound, RFC 3339 UTC timestamps, and JSON Schemas.

---

## Path 2: Call the RBBB reference engine directly from Python, Node, Go, or PHP

If you want to delegate bidding math to the reference `rbbb` engine instead of re-implementing RFC 0001 / RFC 0005 yourself, this repository ships two zero-dependency JSON wrappers in `examples/`:

| Wrapper | Transport | Best for |
| --- | --- | --- |
| [`examples/json_stdio_engine.rb`](../examples/json_stdio_engine.rb) | Persistent NDJSON over `stdin`/`stdout` | Subprocess worker from Python/Node/Go — lowest latency, no open TCP port |
| [`examples/json_http_sidecar.rb`](../examples/json_http_sidecar.rb) | Loopback HTTP/1.1 (`127.0.0.1`) | PHP, Go, containers, or polyglot services calling a local sidecar |

Both wrappers expose the exact same stateless `decide` JSON contract:

**Request (`op: "decide"` or `POST /decide`):**

```json
{
  "op": "decide",
  "configuration": {
    "currency": "USD",
    "opening_minor_units": 10000,
    "increments": [
      { "from_minor_units": 0, "amount_minor_units": 1000 },
      { "from_minor_units": 25000, "amount_minor_units": 2500 }
    ],
    "opens_at": "2032-01-01T12:00:00Z",
    "closes_at": "2032-01-01T13:00:00Z",
    "extension": { "trigger_window_seconds": 300, "duration_seconds": 300 }
  },
  "state": null,
  "command": {
    "command_id": "cmd-1",
    "type": "place_bid",
    "bidder_id": "bidder-a",
    "maximum_minor_units": 24900,
    "effective_at": "2032-01-01T12:15:00Z"
  }
}
```

Pass `"state": null` for a new bidding unit, then persist the returned `"state"` object privately and pass it back on the next command for that unit.

**Response:**

```json
{
  "ok": true,
  "accepted": true,
  "public_events": [ ... ],
  "privileged_events": [ ... ],
  "bidder_notice": {
    "code": "maximum_not_fully_executable",
    "entered_maximum_minor_units": 24900,
    "executable_maximum_minor_units": 24000,
    "next_ladder_minor_units": 25000
  },
  "rejection": null,
  "state": { ... },
  "public_state": { ... }
}
```

### Option 2A: Subprocess JSON stdin/stdout (Python & Node.js)

**Python:**

```python
import json, subprocess

proc = subprocess.Popen(
    ["ruby", "-I", "ruby/engine/lib", "examples/json_stdio_engine.rb"],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    text=True,
)

def decide(config, state, command):
    payload = {"op": "decide", "configuration": config, "state": state, "command": command}
    proc.stdin.write(json.dumps(payload) + "\n")
    proc.stdin.flush()
    return json.loads(proc.stdout.readline())

config = {
    "currency": "USD",
    "opening_minor_units": 10000,
    "increments": [
        {"from_minor_units": 0, "amount_minor_units": 1000},
        {"from_minor_units": 25000, "amount_minor_units": 2500},
    ],
    "opens_at": "2032-01-01T12:00:00Z",
    "closes_at": "2032-01-01T13:00:00Z",
    "extension": {"trigger_window_seconds": 300, "duration_seconds": 300},
}

r1 = decide(config, None, {
    "command_id": "cmd-1",
    "type": "place_bid",
    "bidder_id": "bidder-a",
    "maximum_minor_units": 24900,
    "effective_at": "2032-01-01T12:15:00Z",
})
assert r1["accepted"]
assert r1["bidder_notice"]["executable_maximum_minor_units"] == 24000

r2 = decide(config, r1["state"], {
    "command_id": "cmd-2",
    "type": "place_bid",
    "bidder_id": "bidder-b",
    "maximum_minor_units": 25000,
    "effective_at": "2032-01-01T12:58:00Z",
})
assert r2["accepted"]
assert r2["public_state"]["standing_minor_units"] == 25000
assert r2["public_state"]["closes_at"] == "2032-01-01T13:03:00Z"

proc.stdin.close()
proc.wait()
```

**Node.js:**

```javascript
import { spawn } from "node:child_process";
import readline from "node:readline";

const child = spawn("ruby", ["-I", "ruby/engine/lib", "examples/json_stdio_engine.rb"]);
const lines = readline.createInterface({ input: child.stdout })[Symbol.asyncIterator]();

async function decide(configuration, state, command) {
  child.stdin.write(JSON.stringify({ op: "decide", configuration, state, command }) + "\n");
  const { value } = await lines.next();
  return JSON.parse(value);
}
```

### Option 2B: Localhost JSON HTTP sidecar (`curl`, Go, PHP)

Start the pure-Ruby loopback sidecar (requires no gems):

```sh
ruby -I ruby/engine/lib examples/json_http_sidecar.rb --port 4567
```

Health check and `POST /decide` via `curl`:

```sh
curl -s http://127.0.0.1:4567/health

curl -s -X POST http://127.0.0.1:4567/decide \
  -H "Content-Type: application/json" \
  -d '{
    "configuration": {
      "currency": "USD",
      "opening_minor_units": 10000,
      "increments": [{"from_minor_units": 0, "amount_minor_units": 1000}],
      "opens_at": "2032-01-01T12:00:00Z",
      "closes_at": "2032-01-01T13:00:00Z",
      "extension": null
    },
    "state": null,
    "command": {
      "command_id": "cmd-1",
      "type": "place_bid",
      "bidder_id": "bidder-a",
      "maximum_minor_units": 50000,
      "effective_at": "2032-01-01T12:10:00Z"
    }
  }'
```

**Go:**

```go
resp, err := http.Post("http://127.0.0.1:4567/decide", "application/json", bytes.NewReader(body))
```

**PHP:**

```php
$ctx = stream_context_create([
    'http' => [
        'method' => 'POST',
        'header' => "Content-Type: application/json\r\n",
        'content' => json_encode([
            'configuration' => $config,
            'state' => $currentState, // null on first command
            'command' => $command,
        ], JSON_THROW_ON_ERROR),
    ],
]);
$result = json_decode(file_get_contents('http://127.0.0.1:4567/decide', false, $ctx), true, 512, JSON_THROW_ON_ERROR);
```

---

## Host responsibilities & visibility boundary

Whether you build your own engine or wrap the Ruby reference engine over JSON, the bidding engine is a pure decision boundary — your host application owns:

1. **Per-lot serialization and persistence**: lock the bidding unit (e.g., `SELECT ... FOR UPDATE` or optimistic version check), persist `state` + event logs atomically, and retry or reject stale writes.
2. **Authoritative server time and identity**: stamp `effective_at` on the server (never trust client clocks) and bind `bidder_id` / `operator_id` from verified server-side authentication.
3. **Idempotent command receipts**: record `(command_id -> response)` in the same transaction so network retries return the original result without double-bidding.
4. **Strict public/privileged separation**:
   - **Store privately**: `state`, `final_state`, `privileged_events`.
   - **Broadcast publicly**: `public_events`, `public_state`.
   - **Return only to the submitting bidder**: `bidder_notice` and `rejection` (which may include `executed_floor_minor_units` for `maximum_below_executed_amount`).
5. **Loopback-only sidecar**: never expose `examples/json_http_sidecar.rb` directly to browsers or untrusted networks.
