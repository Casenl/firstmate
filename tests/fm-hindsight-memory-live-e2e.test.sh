#!/usr/bin/env bash
# Opt-in installed-runtime lifecycle verification for Hindsight 0.9.1+.
#
# Set FM_HINDSIGHT_MEMORY_LIVE=1 to opt in and FM_HINDSIGHT_MEMORY_LIVE_BANK to
# the exact recall-only bank mapped to this checkout. The strict verifier first
# proves the real Claude and Codex hook registrations, exact bank, per-prompt
# recall cadence, no retention, no seed or import, no write tools, and API
# reachability. It then invokes the installed release's exact vendor hook
# entrypoints with Claude/Codex payload shapes for SessionStart,
# UserPromptSubmit, Stop, compact SessionStart, and the next prompt. Only
# read-only recall reaches the configured service; retain is disabled and every
# cache/diagnostic artifact is redirected to an isolated HOME. Existing
# Claude/Codex hook-layer live suites own vendor delivery itself.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_HINDSIGHT_MEMORY_LIVE claude codex node jq

BANK=${FM_HINDSIGHT_MEMORY_LIVE_BANK:-}
case "$BANK" in
  *[!A-Za-z0-9._:-]*|'') fail 'FM_HINDSIGHT_MEMORY_LIVE_BANK must be one exact bank id' ;;
esac

REAL_HOME=${HOME:?}
REAL_CONFIG=${HINDSIGHT_CONFIG:-$REAL_HOME/.hindsight/coding-agent.json}
RUNTIME="$REAL_HOME/.hindsight/coding-agents"
[ -f "$RUNTIME/package.json" ] || fail "installed Hindsight runtime is absent at $RUNTIME"
VERSION=$(jq -r '.version // "unknown"' "$RUNTIME/package.json")
CLAUDE_VERSION=$(claude --version 2>&1) || fail 'claude --version failed'
CODEX_VERSION=$(codex --version 2>&1) || fail 'codex --version failed'

TMP_ROOT=$(fm_test_tmproot fm-hindsight-memory-live)
LAB="$TMP_ROOT/lab"
mkdir -p "$LAB/home" "$LAB/out"
DIAG="$LAB/diag.jsonl"
TRANSCRIPT="$LAB/transcript.jsonl"
: >"$TRANSCRIPT"

PROBE_OUT="$LAB/probe.out"
HOME="$REAL_HOME" HINDSIGHT_CONFIG="$REAL_CONFIG" \
  node "$ROOT/bin/fm-secondmate-memory-probe.mjs" config "$ROOT" recall-only "$BANK" claude,codex \
  --strict --cadence prompt --retain none --seed off >"$PROBE_OUT" 2>&1 ||
  fail "installed runtime/config does not satisfy recall-only interactive policy: $(sed -n '1,12p' "$PROBE_OUT")"

run_event() { # <entrypoint> <json> <output-name>
  local entry=$1 payload=$2 name=$3
  printf '%s\n' "$payload" | HOME="$LAB/home" HINDSIGHT_CONFIG="$REAL_CONFIG" \
    HINDSIGHT_DIAG_FILE="$DIAG" node "$RUNTIME/dist/$entry" >"$LAB/out/$name" 2>"$LAB/out/$name.err" ||
    fail "$entry rejected its vendor payload: $(sed -n '1,8p' "$LAB/out/$name.err")"
}

exercise_harness() { # <claude|codex> <diagnostic-harness>
  local prefix=$1 diag_harness=$2 session="hindsight-live-$1"
  run_event "$prefix-sessionstart-hook.js" \
    "{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"session_id\":\"$session\",\"cwd\":\"$ROOT\"}" "$prefix-start"
  run_event "$prefix-hook.js" \
    "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"$session\",\"cwd\":\"$ROOT\",\"prompt\":\"tokenless lifecycle fixture one\"}" "$prefix-prompt-one"
  run_event "$prefix-stop-hook.js" \
    "{\"hook_event_name\":\"Stop\",\"session_id\":\"$session\",\"cwd\":\"$ROOT\",\"transcript_path\":\"$TRANSCRIPT\"}" "$prefix-stop"
  run_event "$prefix-sessionstart-hook.js" \
    "{\"hook_event_name\":\"SessionStart\",\"source\":\"compact\",\"session_id\":\"$session\",\"cwd\":\"$ROOT\"}" "$prefix-compact"
  run_event "$prefix-hook.js" \
    "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"$session\",\"cwd\":\"$ROOT\",\"prompt\":\"tokenless lifecycle fixture two\"}" "$prefix-prompt-two"

  jq -n -e --arg harness "$diag_harness" --arg bank "$BANK" '
    [inputs | select(.harness == $harness and .event == "session_start" and .bank == $bank)] | length >= 1
  ' "$DIAG" >/dev/null || fail "$prefix recorded no SessionStart on $BANK"
  jq -n -e --arg harness "$diag_harness" '
    [inputs | select(.harness == $harness and .event == "session_compacted")] | length >= 1
  ' "$DIAG" >/dev/null || fail "$prefix recorded no compact lifecycle event"
  jq -n -e --arg harness "$diag_harness" '
    [inputs | select(.harness == $harness and .event == "inject_recall")] | length >= 2
  ' "$DIAG" >/dev/null || fail "$prefix did not reinject recall after compaction"
  jq -n -e --arg harness "$diag_harness" '
    [inputs | select(.harness == $harness and .event == "retain_disabled")] | length >= 1
  ' "$DIAG" >/dev/null || fail "$prefix Stop did not prove retention disabled"
}

exercise_harness claude claude-code
exercise_harness codex codex

! jq -e 'select(.event != "retain_disabled" and (.event | test("^retain_|^seed_|survey_refresh|deepen_|page")))' "$DIAG" >/dev/null \
  || fail 'installed recall-only lifecycle emitted a write event'

printf 'ok - Hindsight %s with Claude %s and Codex %s proved SessionStart, per-prompt recall, Stop-without-retain, and post-compaction reinjection\n' \
  "$VERSION" "$CLAUDE_VERSION" "$CODEX_VERSION"
