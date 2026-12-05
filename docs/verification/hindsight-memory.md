# Hindsight memory verification

## 2026-12-03 baseline

The implementation was developed against installed
`@vectorize-io/hindsight-coding-agents` 0.9.1, Claude Code 2.1.335, and Codex CLI
0.173.0. Both user hook files registered `SessionStart`, `UserPromptSubmit`, and
`Stop` at inspection time. No live Hindsight service was changed or written as
part of this verification.

Source inspection of the installed 0.9.1 entrypoints established the lifecycle
contract enforced by the verifier:

- Claude and Codex install separate exact entrypoints for `SessionStart`,
  `UserPromptSubmit`, and `Stop`;
- compact `SessionStart` (`source=compact`) and supported post-compact events
  clear the session injection marker and emit `session_compacted`;
- the next prompt can inject recall again;
- `retainSessions:false` makes `Stop` emit `retain_disabled` without a retain;
- `writeTools:false` removes the native MCP write tools.

## Portable regression

Run:

```sh
bin/fm-test-run.sh tests/fm-hindsight-memory.test.sh
bin/fm-test-run.sh tests/fm-secondmate-memory.test.sh
```

The shared suite uses a stand-in 0.9.1 layout and a loopback read-only API. It
proves schema and dual-owner refusal, explicit repository intake, physical
worktree-to-bank resolution, prompt cadence, retention and seed controls,
refusal of every Hindsight MCP exposure, including the native server, the
per-worker Claude MCP deny and Codex MCP launch override, credential redaction,
the Codex parent recall endpoint and its compaction recovery command, and
compaction evidence. The legacy suite protects the merged
SecondMate compatibility contract.

## Installed-runtime opt-in

`tests/fm-hindsight-memory-live-e2e.test.sh` verifies the installed release and
real Claude/Codex registrations without writing to the memory service. Opt in
with its control variable and name the exact recall-only bank already mapped to
this checkout:

```sh
FM_HINDSIGHT_MEMORY_LIVE=1 FM_HINDSIGHT_MEMORY_LIVE_BANK=<bank-id> \
  bin/fm-test-run.sh tests/fm-hindsight-memory-live-e2e.test.sh
```

The test first performs the strict online recall-only check. It then redirects
all session cache and diagnostic material to a temporary home and invokes the
installed Claude and Codex entrypoints with their vendor payload shapes for
startup, prompt, stop, compaction, and the next prompt. It requires two recall
injections per harness, one after compaction, and a retention-disabled Stop,
while rejecting any write event. Recalled output stays in temporary files and
is never printed.

The existing `fm-codex-hook-layer-live-e2e.test.sh` and Claude session-start and
Stop live suites separately verify that the installed harnesses deliver their
registered lifecycle hooks. Pane-backed Codex workers remain outside that
native-hook posture: the Codex hook-layer live suite protects Firstmate's
`--disable hooks` boundary, while the portable shared suite proves the
read-only parent recall replacement.
