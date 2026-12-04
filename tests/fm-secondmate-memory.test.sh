#!/usr/bin/env bash
# tests/fm-secondmate-memory.test.sh - declared Hindsight memory posture for
# persistent secondmates (bin/fm-secondmate-memory.sh and its host-side
# evaluator bin/fm-secondmate-memory-probe.mjs).
#
# Every case builds a sandbox user home holding a stand-in native runtime
# (package.json plus the Claude and Codex hook entry points), the harness hook
# registrations, and the runtime's config file, so nothing reads the operator's
# real Hindsight setup. Covered: the declaration schema, backward compatibility
# for undeclared secondmates, both supported harnesses, recall-only
# enforcement, disabled inertness, missing runtime, hooks, config, token, and
# connectivity, a wrong bank, Hindsight MCP servers and plugins left
# available to a recall-only or disabled secondmate, the launch gate and seed
# gate, the remote route
# through fm-on.sh, event-based verification, and that no token, prompt, or
# session id is ever printed.
set -u

# shellcheck source=tests/secondmate-helpers.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/secondmate-helpers.sh"

TMP_ROOT=$(fm_test_tmproot fm-secondmate-memory)
export FM_BACKEND=tmux
# The operator's own memory environment must not leak into any case.
while IFS= read -r var; do unset "$var"; done < <(compgen -e | grep '^HINDSIGHT_' || true)
unset CLAUDE_CONFIG_DIR CODEX_HOME

TOKEN=fm-test-secret-token-7f3a91
# The runtime settings a recall-only home needs (runtime 0.9.1 defaults each to
# true): no session write-back, no write tools, no git/page seeding, and no
# bank-configuration import.
RECALL_ONLY='{"retainSessions":false,"writeTools":false,"autoSeed":false,"manageBankConfig":false}'
SERVER_PID=
cleanup_server() { [ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true; }
# fm-spawn stages each launch under /tmp/fm-<id>, outside the fixture world.
trap 'cleanup_server; rm -rf /tmp/fm-smem /tmp/fm-plain; fm_test_cleanup' EXIT

command -v node >/dev/null 2>&1 || { echo "1..0 # SKIP node is not installed"; exit 0; }

# new_world <name>: user home u/, primary home h/ routing local secondmate
# "mate" at m/, Claude as the secondmate harness. Echoes the world dir.
new_world() {
  local w="$TMP_ROOT/$1"
  mkdir -p "$w/u" "$w/h/config" "$w/h/data" "$w/h/state" "$w/m/state" "$w/m/config"
  printf -- '- mate - test mate (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$w/m" >"$w/h/data/secondmates.md"
  printf 'claude\n' >"$w/h/config/secondmate-harness"
  printf '%s\n' "$w"
}

install_runtime() { # <user-home>
  local d="$1/.hindsight/coding-agents" h f
  mkdir -p "$d/dist"
  printf '{"name":"@vectorize-io/hindsight-coding-agents","version":"0.9.1"}\n' >"$d/package.json"
  for h in claude codex; do
    for f in "$h-hook.js" "$h-sessionstart-hook.js" "$h-stop-hook.js"; do
      printf '// stand-in\n' >"$d/dist/$f"
    done
  done
}

# register_hooks <user-home> <claude|codex> [event...]: write that harness's
# user hook file naming the runtime's entry points (default: all three).
register_hooks() {
  local u=$1 h=$2 file dir sep='' event script body=''
  shift 2
  [ "$#" -gt 0 ] || set -- SessionStart UserPromptSubmit Stop
  if [ "$h" = claude ]; then dir="$u/.claude" file=settings.json; else dir="$u/.codex" file=hooks.json; fi
  mkdir -p "$dir"
  for event in "$@"; do
    case "$event" in
      SessionStart) script="$h-sessionstart-hook.js" ;;
      UserPromptSubmit) script="$h-hook.js" ;;
      Stop) script="$h-stop-hook.js" ;;
    esac
    body="$body$sep\"$event\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"node \\\"$u/.hindsight/coding-agents/dist/$script\\\"\"}]}]"
    sep=,
  done
  printf '{"hooks":{%s}}\n' "$body" >"$dir/$file"
}

write_config() { # <user-home> <json>
  mkdir -p "$1/.hindsight"
  printf '%s\n' "$2" >"$1/.hindsight/coding-agent.json"
}

# A ready recall-and-retain host for "mate": runtime, both harnesses' hooks,
# self-hosted server with a token, opt-in only, the mate home mapped.
ready_host() { # <w> [extra-json-fields]
  local w=$1 extra=${2:-}
  install_runtime "$w/u"
  register_hooks "$w/u" claude
  register_hooks "$w/u" codex
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"resolveWorktrees\":false,\"mapPathToBank\":{\"$w/m\":\"bank-good\"}$extra}"
}

declare_mate() { printf '%s\n' "$2" >"$1/h/config/secondmate-memory"; }

mem() { # <w> <args...>
  local w=$1
  shift
  HOME="$w/u" FM_HOME="$w/h" "$ROOT/bin/fm-secondmate-memory.sh" "$@"
}

no_secret() { # <output> <label>
  assert_not_contains "$1" "$TOKEN" "$2 printed the token"
}

test_schema_validation() {
  local w out rc line
  w=$(new_world schema)
  declare_mate "$w" '# memory posture
mate posture=recall-and-retain bank=bank-good harnesses=codex,claude placement=local'
  out=$(mem "$w" validate) || fail "valid declaration rejected"
  assert_contains "$out" 'ok: config/secondmate-memory' "validate did not confirm"
  out=$(mem "$w" show mate) || fail "show failed"
  assert_equals 'mate posture=recall-and-retain bank=bank-good harnesses=claude,codex placement=local' "$out" "show did not normalize"
  out=$(mem "$w" show other)
  rc=$?
  expect_code 3 "$rc" "show of an undeclared id"
  for line in \
    'mate posture=forgetful bank=b harnesses=claude placement=local|posture must be' \
    'mate posture=disabled bank=b harnesses=none placement=local|needs bank=none' \
    'mate posture=disabled bank=none harnesses=claude placement=local|needs harnesses=none' \
    'mate posture=recall-only bank=none harnesses=claude placement=local|exact bank id' \
    'mate posture=recall-only bank=b harnesses=pi placement=local|harnesses must be' \
    'mate posture=recall-only bank=b harnesses=claude,claude placement=local|harnesses must be' \
    'mate posture=recall-only bank=b harnesses=claude|missing placement=' \
    'mate posture=recall-only bank=b harnesses=claude placement=moon|placement must be' \
    'mate posture=recall-only bank=b harnesses=claude placement=local color=red|unknown key' \
    'mate posture=recall-only posture=disabled bank=b harnesses=claude placement=local|appears twice' \
    'mate recall-only|expected key=value'; do
    declare_mate "$w" "${line%%|*}"
    out=$(mem "$w" validate 2>&1)
    rc=$?
    expect_code 1 "$rc" "malformed declaration '${line%%|*}'"
    assert_contains "$out" "line 1: " "error did not name the line"
    assert_contains "$out" "${line#*|}" "wrong error for '${line%%|*}'"
  done
  printf 'mate posture=disabled bank=none harnesses=none placement=local\nmate posture=disabled bank=none harnesses=none placement=local\n' >"$w/h/config/secondmate-memory"
  out=$(mem "$w" validate 2>&1) && fail "duplicate id accepted"
  assert_contains "$out" 'declared twice' "duplicate id not named"
  declare_mate "$w" 'mate posture=disabled bank=none harnesses=none placement=remote'
  out=$(mem "$w" validate 2>&1) && fail "placement mismatch accepted"
  assert_contains "$out" 'routes it as local' "placement mismatch not named"
  # A malformed file refuses every launch, declared or not.
  declare_mate "$w" 'mate posture=bogus'
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) && fail "gate passed on a malformed file"
  assert_contains "$out" 'malformed' "gate did not name the malformed file"
  pass "the declaration schema is validated line by line and a malformed file refuses launches"
}

test_undeclared_secondmates_unchanged() {
  local w out
  w=$(new_world undeclared)
  ready_host "$w"
  # No declaration file at all: a migration warning, no marker, success.
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) || fail "gate refused an undeclared secondmate"
  assert_contains "$out" 'SECONDMATE_MEMORY: WARNING: secondmate mate has no memory declaration' "no warning without a declaration file"
  assert_absent "$w/m/state/hindsight-memory/declaration" "gate marked an undeclared secondmate"
  # A declaration file that does not name this secondmate: notice, stale
  # marker removed, the diagnostic log it already wrote kept.
  declare_mate "$w" 'other posture=disabled bank=none harnesses=none placement=local'
  mkdir -p "$w/m/state/hindsight-memory"
  printf 'posture=recall-only\n' >"$w/m/state/hindsight-memory/declaration"
  printf '{}\n' >"$w/m/state/hindsight-memory/diag.jsonl"
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) || fail "gate refused an undeclared secondmate"
  assert_contains "$out" 'SECONDMATE_MEMORY: WARNING: secondmate mate has no memory declaration' "no migration notice"
  assert_absent "$w/m/state/hindsight-memory/declaration" "stale marker survived"
  assert_present "$w/m/state/hindsight-memory/diag.jsonl" "gate removed recorded evidence"
  out=$(mem "$w" status)
  assert_contains "$out" 'mate undeclared placement=local' "status did not list the undeclared secondmate"
  assert_contains "$out" 'other declared but not registered' "status hid an unrouted declaration"
  out=$(mem "$w" check mate)
  expect_code 3 "$?" "check of an undeclared secondmate"
  pass "an undeclared secondmate launches unchanged and is reported for migration"
}

test_recall_and_retain_both_harnesses() {
  local w out
  w=$(new_world retain)
  ready_host "$w"
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=claude,codex placement=local'
  out=$(mem "$w" check mate --offline) || fail "a ready recall-and-retain host failed: $out"
  assert_contains "$out" 'ok hooks claude: SessionStart, UserPromptSubmit, Stop' "claude hooks not proven"
  assert_contains "$out" 'ok hooks codex: SessionStart, UserPromptSubmit, Stop' "codex hooks not proven"
  assert_contains "$out" 'ok bank codex: bank-good via mapPathToBank' "codex bank not proven"
  assert_contains "$out" 'ok retain claude: retainSessions:true' "retain posture not proven"
  no_secret "$out" check
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) || fail "gate refused a ready secondmate: $out"
  assert_present "$w/m/state/hindsight-memory/declaration" "gate did not write the launch marker"
  [ "$(stat -c %a "$w/m/state/hindsight-memory" 2>/dev/null || stat -f %Lp "$w/m/state/hindsight-memory")" = 700 ] \
    || fail "marker directory is not owner-only"
  # A recall-and-retain mate needs the Stop hook.
  register_hooks "$w/u" codex SessionStart UserPromptSubmit
  out=$(mem "$w" check mate --offline) && fail "missing codex Stop hook passed"
  assert_contains "$out" "fail hooks codex: $w/u/.codex/hooks.json lacks the runtime's Stop hook" "missing Stop hook not named"
  # The secondmate's own harness must be covered by the declaration.
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=codex placement=local'
  register_hooks "$w/u" codex
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) && fail "gate accepted an uncovered harness"
  assert_contains "$out" 'runs claude, but its memory declaration covers only codex' "uncovered harness not named"
  pass "recall-and-retain is proven for Claude and Codex and refused when a harness is not wired"
}

test_recall_only_enforced() {
  local w out
  w=$(new_world recall-only)
  ready_host "$w"
  declare_mate "$w" 'mate posture=recall-only bank=bank-good harnesses=claude placement=local'
  out=$(mem "$w" check mate --offline) && fail "recall-only passed with retain and write tools on"
  assert_contains "$out" 'a recall-only secondmate needs retainSessions:false' "retain not refused"
  assert_contains "$out" 'must not get write tools' "write tools not refused"
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) && fail "gate launched a retaining recall-only secondmate"
  assert_contains "$out" 'launch refused' "gate refusal not stated"
  assert_absent "$w/m/state/hindsight-memory/declaration" "refused gate wrote a marker"
  # Retain and write tools off is not enough while the runtime 0.9.1 defaults
  # (autoSeed and manageBankConfig true) still seed git history and pages into
  # the bank and import its configuration at session start.
  ready_host "$w" ",\"paths\":{\"$w/m\":{\"retainSessions\":false,\"writeTools\":false}}"
  out=$(mem "$w" check mate --offline) && fail "recall-only passed while the runtime would seed and configure its bank"
  assert_contains "$out" 'needs autoSeed:false' "auto-seed not refused"
  assert_contains "$out" 'needs manageBankConfig:false' "bank configuration import not refused"
  # Turning all four off for this one home through a path override passes,
  # while an environment fallback cannot override the file.
  ready_host "$w" ",\"paths\":{\"$w/m\":$RECALL_ONLY}"
  out=$(mem "$w" check mate --offline) || fail "path override did not satisfy recall-only: $out"
  assert_contains "$out" 'ok seed claude: autoSeed:false' "auto-seed off not reported"
  assert_contains "$out" 'ok bank-config claude: manageBankConfig:false' "bank config off not reported"
  assert_contains "$out" 'ok retain claude: retainSessions:false' "retain off not reported"
  assert_contains "$out" 'ok write-tools claude: writeTools:false' "write tools off not reported"
  ready_host "$w" ",\"retainSessions\":true"
  out=$(HINDSIGHT_RETAIN_SESSIONS=false HINDSIGHT_WRITE_TOOLS=false mem "$w" check mate --offline) \
    && fail "environment fallback outranked the file"
  assert_contains "$out" 'needs retainSessions:false' "file layer was not authoritative"
  # A bank section can also switch retain off for the declared bank.
  ready_host "$w" ",\"banks\":{\"bank-good\":$RECALL_ONLY}"
  mem "$w" check mate --offline >/dev/null || fail "bank section did not satisfy recall-only"
  pass "a recall-only secondmate must have retainSessions:false, no write tools, and no seeding or bank configuration"
}

test_disabled_is_inert() {
  local w out
  w=$(new_world disabled)
  declare_mate "$w" 'mate posture=disabled bank=none harnesses=none placement=local'
  out=$(mem "$w" check mate --offline) || fail "disabled failed with no runtime: $out"
  assert_contains "$out" 'no memory hook can run' "absent runtime not reported inert"
  ready_host "$w"
  out=$(mem "$w" check mate --offline) && fail "disabled passed while the home is mapped to a bank"
  assert_contains "$out" 'would give' "active memory not named"
  # Opting in every repository (no optInOnly) is just as active.
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\"}"
  out=$(mem "$w" check mate --offline) && fail "disabled passed with memory on for every repository"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"mapPathToBank\":{\"$w/other\":\"bank-good\"}}"
  out=$(mem "$w" check mate --offline) || fail "disabled failed for a home that is not opted in: $out"
  assert_contains "$out" 'is not opted in' "not-opted-in reason missing"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"paths\":{\"$w/m\":{\"disabled\":true}}}"
  mem "$w" check mate --offline >/dev/null || fail "a disabled path section did not count as inert"
  pass "disabled stays inert and is refused when the host would give the home memory"
}

test_missing_pieces_refused() {
  local w out
  w=$(new_world missing)
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=claude placement=local'
  ready_host "$w"
  rm -rf "$w/u/.hindsight/coding-agents"
  out=$(mem "$w" check mate --offline) && fail "missing runtime passed"
  assert_contains "$out" 'fail runtime: no native runtime' "missing runtime not named"
  ready_host "$w"
  rm -f "$w/u/.claude/settings.json"
  out=$(mem "$w" check mate --offline) && fail "missing hooks passed"
  assert_contains "$out" 'fail hooks claude:' "missing hooks not named"
  ready_host "$w"
  rm -f "$w/u/.hindsight/coding-agent.json"
  out=$(mem "$w" check mate --offline) && fail "missing config passed"
  assert_contains "$out" 'coding-agent.json is absent' "missing config not named"
  printf '{"serverMode": ' >"$w/u/.hindsight/coding-agent.json"
  out=$(mem "$w" check mate --offline) && fail "invalid config passed"
  assert_contains "$out" 'not valid JSON' "invalid config not named"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"optInOnly\":true,\"mapPathToBank\":{\"$w/m\":\"bank-good\"}}"
  out=$(mem "$w" check mate --offline) && fail "missing token passed"
  assert_contains "$out" 'fail token claude: no apiToken configured' "missing token not named"
  write_config "$w/u" "{\"optInOnly\":true,\"mapPathToBank\":{\"$w/m\":\"bank-good\"}}"
  out=$(mem "$w" check mate --offline) && fail "Cloud without a token passed"
  assert_contains "$out" 'Hindsight Cloud with no apiToken leaves memory off' "Cloud off-switch not named"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"mapPathToBank\":{\"$w/m\":\"bank-wrong\"}}"
  out=$(mem "$w" check mate --offline) && fail "wrong bank passed"
  assert_contains "$out" 'resolves to bank bank-wrong (via mapPathToBank), declared bank-good' "wrong bank not named"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\"}"
  out=$(mem "$w" check mate --offline) && fail "a template bank passed"
  assert_contains "$out" 'resolves through a bank-id template' "template bank not refused"
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true}"
  out=$(mem "$w" check mate --offline) && fail "a home that is not opted in passed"
  assert_contains "$out" 'is not opted in' "missing opt-in not named"
  no_secret "$out" "missing-piece checks"
  pass "a missing runtime, hook, config, token, opt-in, or exact bank refuses the posture"
}

test_connectivity_probe() {
  local w out port url_secret='fm-url-secret-91ab'
  w=$(new_world connectivity)
  ready_host "$w"
  sed -i.bak "s|http://127.0.0.1:1|http://$url_secret@127.0.0.1:1|" "$w/u/.hindsight/coding-agent.json"
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=claude placement=local'
  out=$(mem "$w" check mate) && fail "an unreachable server passed"
  assert_contains "$out" 'fail connectivity: configured API unreachable' "unreachable server not named"
  assert_not_contains "$out" "$url_secret" 'connectivity check printed URL credentials'
  # The launch gate leaves reachability to check.
  mem "$w" gate mate claude "$w/m" >/dev/null 2>&1 || fail "gate refused on reachability"
  node -e '
const http = require("http"), fs = require("fs");
const [portFile, authFile, token] = process.argv.slice(1);
const s = http.createServer((q, r) => {
  fs.appendFileSync(authFile, (q.headers.authorization === "Bearer " + token ? "match" : "mismatch") + " " + q.url + "\n");
  r.writeHead(200, { "content-type": "application/json" });
  r.end("{}");
});
s.listen(0, "127.0.0.1", () => fs.writeFileSync(portFile, String(s.address().port)));
' "$w/port" "$w/auth" "$TOKEN" &
  SERVER_PID=$!
  for _ in $(seq 1 100); do [ -s "$w/port" ] && break; sleep 0.05; done
  port=$(cat "$w/port")
  ready_host "$w"
  sed -i.bak "s|http://127.0.0.1:1|http://127.0.0.1:$port|" "$w/u/.hindsight/coding-agent.json"
  out=$(mem "$w" check mate) || fail "a reachable server failed: $out"
  assert_contains "$out" "ok connectivity: configured API answered HTTP 200" "reachability not proven"
  assert_grep "match /v1/version" "$w/auth" "the probe did not present the configured token"
  no_secret "$out" "connectivity check"
  cleanup_server
  SERVER_PID=
  pass "check probes reachability with the configured token without printing it"
}

write_events() { # <w> <json-lines...>
  mkdir -p "$1/m/state/hindsight-memory"
  : >"$1/m/state/hindsight-memory/diag.jsonl"
  local w=$1
  shift
  printf '%s\n' "$@" >>"$w/m/state/hindsight-memory/diag.jsonl"
}

test_verify_events() {
  local w out q='"query":"PRIVATE PROMPT TEXT"' s='"session":"sess-0123456789"'
  w=$(new_world verify)
  ready_host "$w"
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=claude placement=local'
  out=$(mem "$w" verify mate) && fail "verify passed before any launch under the declaration"
  assert_contains "$out" 'has not been launched under its memory declaration' "missing launch not named"
  mem "$w" gate mate claude "$w/m" >/dev/null 2>&1 || fail "gate refused"
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good","ms":5}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":3,$q}" \
    "{\"ts\":\"2026-12-03T10:00:09Z\",\"harness\":\"claude-code\",\"event\":\"retain_ok\",\"turns\":2,$s}"
  out=$(mem "$w" verify mate) || fail "verify rejected injection plus retain: $out"
  assert_contains "$out" 'session_start=1 declared_bank=1 other_bank=0 injection=1 retain_ok=1' "counts missing"
  assert_not_contains "$out" 'PRIVATE PROMPT TEXT' "verify printed a prompt"
  assert_not_contains "$out" 'sess-0123456789' "verify printed a session id"
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}" \
    '{"ts":"2026-12-03T10:00:05Z","harness":"claude-code","event":"retain_failed","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:09Z\",\"harness\":\"claude-code\",\"event\":\"retain_ok\",$s}"
  out=$(mem "$w" verify mate) || fail "legacy verify stayed red after a transient failure and a later retain: $out"
  assert_contains "$out" 'failures=1' "transient failure was not reported"
  out=$(mem "$w" verify mate --since 1796300000) && fail "verify passed with no events after --since"
  assert_contains "$out" 'total=0' "--since did not filter"
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}"
  out=$(mem "$w" verify mate) && fail "recall-and-retain passed without a retain"
  assert_contains "$out" 'no successful retain recorded yet' "missing retain not named"
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-other"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}" \
    "{\"ts\":\"2026-12-03T10:00:09Z\",\"harness\":\"claude-code\",\"event\":\"retain_ok\",$s}"
  out=$(mem "$w" verify mate) && fail "verify accepted a foreign bank"
  assert_contains "$out" 'name a bank other than bank-good' "foreign bank not named"
  ready_host "$w" ",${RECALL_ONLY:1:-1}"
  declare_mate "$w" 'mate posture=recall-only bank=bank-good harnesses=claude placement=local'
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}" \
    "{\"ts\":\"2026-12-03T10:00:09Z\",\"harness\":\"claude-code\",\"event\":\"retain_disabled\",\"bank\":\"bank-good\",$s}"
  mem "$w" verify mate >/dev/null || fail "recall-only rejected injection with retain disabled"
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}"
  out=$(mem "$w" verify mate) || fail "legacy recall-only verify required retain_disabled evidence: $out"
  register_hooks "$w/u" claude SessionStart UserPromptSubmit
  out=$(mem "$w" check mate --offline) || fail "legacy recall-only check required a Stop hook: $out"
  assert_contains "$out" 'ok hooks claude: SessionStart, UserPromptSubmit registered' "legacy recall-only hooks not proven"
  register_hooks "$w/u" claude
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}" \
    "{\"ts\":\"2026-12-03T10:00:09Z\",\"harness\":\"claude-code\",\"event\":\"retain_disabled\",\"bank\":\"bank-good\",$s}"
  printf '%s\n' "{\"ts\":\"2026-12-03T10:00:10Z\",\"harness\":\"claude-code\",\"event\":\"retain_ok\",$s}" >>"$w/m/state/hindsight-memory/diag.jsonl"
  out=$(mem "$w" verify mate) && fail "recall-only accepted a retain"
  assert_contains "$out" 'retains recorded for a recall-only secondmate' "retain under recall-only not named"
  # Runtime seeding writes git history and pages into the bank; recall-only
  # must not own the bank that way either.
  write_events "$w" \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"seed_started","bank":"bank-good"}' \
    '{"ts":"2026-12-03T10:00:00Z","harness":"claude-code","event":"session_start","bank":"bank-good"}' \
    "{\"ts\":\"2026-12-03T10:00:01Z\",\"harness\":\"claude-code\",\"event\":\"inject_recall\",\"count\":1,$q}" \
    '{"ts":"2026-12-03T10:00:02Z","harness":"claude-code","event":"deepen_started","bank":"bank-good"}'
  out=$(mem "$w" verify mate) && fail "recall-only accepted runtime seeding"
  assert_contains "$out" 'seed=2' "seed events not counted"
  assert_contains "$out" 'seed or deepen writes recorded for a recall-only secondmate' "seeding under recall-only not named"
  declare_mate "$w" 'mate posture=disabled bank=none harnesses=none placement=local'
  out=$(mem "$w" verify mate) && fail "disabled accepted memory events"
  assert_contains "$out" 'memory events recorded for a disabled secondmate' "active disabled mate not named"
  write_events "$w"
  : >"$w/m/state/hindsight-memory/diag.jsonl"
  mem "$w" verify mate >/dev/null || fail "disabled rejected a silent log"
  pass "verify proves each posture from the secondmate's own runtime events and prints only counts"
}

# A copy of bin/ whose fm-on.sh runs the command "on the host" in this machine,
# under the host's own user home, and logs every call.
remote_world() { # <name> -> echoes w
  local w
  w=$(new_world "$1")
  mkdir -p "$w/root" "$w/ru"
  cp -R "$ROOT/bin" "$w/root/bin"
  cat >"$w/root/bin/fm-on.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FM_FAKE_ON_LOG"
[ "${FM_FAKE_ON_MODE:-}" != unreachable ] || exit 255
shift
cmd=$1
shift
exec env -u CLAUDE_CONFIG_DIR HOME="$FM_FAKE_REMOTE_USER_HOME" FM_HOME="$FM_FAKE_REMOTE_HOME" "$(dirname "$0")/$cmd" "$@"
SH
  chmod +x "$w/root/bin/fm-on.sh"
  printf -- '- rmate - remote mate (host: fakehost; root: /srv/firstmate; home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$w/m" >"$w/h/data/secondmates.md"
  printf '%s\n' "$w"
}

rmem() { # <w> <args...>
  local w=$1
  shift
  HOME="$w/u" FM_HOME="$w/h" FM_FAKE_ON_LOG="$w/on.log" FM_FAKE_REMOTE_USER_HOME="$w/ru" FM_FAKE_REMOTE_HOME="$w/m" \
    "$w/root/bin/fm-secondmate-memory.sh" "$@"
}

test_remote_route() {
  local w out rc
  w=$(remote_world remote)
  # Undeclared remote secondmates make no extra host call.
  declare_mate "$w" 'mate posture=disabled bank=none harnesses=none placement=local'
  rmem "$w" gate rmate claude >/dev/null 2>&1 || fail "gate refused an undeclared remote secondmate"
  assert_absent "$w/on.log" "an undeclared remote secondmate cost a host call"
  # The host's own runtime and the home's own Claude account pin decide.
  install_runtime "$w/ru"
  mkdir -p "$w/pinned-claude"
  printf '%s\n' "$w/pinned-claude" >"$w/m/config/claude-account"
  register_hooks "$w/ru" claude
  mv "$w/ru/.claude/settings.json" "$w/pinned-claude/settings.json"
  write_config "$w/ru" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"resolveWorktrees\":false,\"mapPathToBank\":{\"$w/m\":\"bank-good\"},${RECALL_ONLY:1:-1}}"
  declare_mate "$w" 'rmate posture=recall-only bank=bank-good harnesses=claude placement=remote'
  out=$(rmem "$w" check rmate --offline) || fail "remote recall-only check failed: $out"
  assert_contains "$out" "registered in $w/pinned-claude/settings.json" "the home's own account pin was not used"
  assert_grep 'rmate fm-secondmate-memory.sh probe' "$w/on.log" "check did not run on the host"
  assert_grep '--home-account' "$w/on.log" "remote probe did not resolve the home's own pin"
  out=$(rmem "$w" gate rmate claude 2>&1) || fail "remote gate refused: $out"
  assert_present "$w/m/state/hindsight-memory/declaration" "remote gate did not mark the host home"
  no_secret "$out" "remote gate"
  # A misconfigured host refuses, and an unreachable one is unknown, not a refusal.
  write_config "$w/ru" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"mapPathToBank\":{\"$w/m\":\"bank-good\"}}"
  out=$(rmem "$w" gate rmate claude 2>&1)
  rc=$?
  expect_code 1 "$rc" "remote gate on a retaining host"
  assert_contains "$out" 'needs retainSessions:false' "remote refusal reason missing"
  out=$(FM_FAKE_ON_MODE=unreachable rmem "$w" gate rmate claude 2>&1)
  rc=$?
  expect_code 255 "$rc" "remote gate over a failed SSH transport"
  assert_contains "$out" 'completion unknown' "unknown remote completion not named"
  declare_mate "$w" 'rmate posture=recall-only bank=bank-good harnesses=claude placement=local'
  out=$(rmem "$w" gate rmate claude 2>&1) && fail "gate accepted a placement that contradicts the route"
  assert_contains "$out" 'routes it as remote' "placement contradiction not named"
  # The host's own MCP configuration decides, never the primary's.
  declare_mate "$w" 'rmate posture=recall-only bank=bank-good harnesses=claude placement=remote'
  write_config "$w/ru" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"resolveWorktrees\":false,\"mapPathToBank\":{\"$w/m\":\"bank-good\"},${RECALL_ONLY:1:-1}}"
  claude_state "$w/u" "{\"mcpServers\":{\"hindsight\":$HS_SERVER}}"
  rmem "$w" check rmate --offline >/dev/null || fail "the primary's MCP server refused a remote secondmate"
  claude_state "$w/pinned-claude" "{\"mcpServers\":{\"hindsight\":$HS_SERVER}}"
  out=$(rmem "$w" check rmate --offline) && fail "the remote account's Hindsight MCP server passed"
  assert_contains "$out" "fail mcp claude: Hindsight MCP server hindsight from $w/pinned-claude/.claude.json" "remote account server not named"
  no_secret "$out" "remote mcp check"
  pass "a remote secondmate is checked on its own host with its own account pin"
}

test_shared_declaration_remote_route() {
  local w out rc
  w=$(remote_world shared-remote)
  printf 'secondmate:rmate posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=remote\n' \
    >"$w/h/config/hindsight-memory"
  out=$(rmem "$w" check rmate --offline) || fail "shared remote disabled check failed: $out"
  assert_contains "$out" 'ok inert:' 'shared remote check did not prove the host inert'
  assert_grep 'rmate fm-hindsight-memory.sh host-probe' "$w/on.log" 'shared remote declaration did not use the generic host verifier'
  out=$(rmem "$w" gate rmate claude 2>&1) || fail "shared remote gate refused: $out"
  assert_present "$w/m/state/hindsight-memory/declaration" 'shared remote gate did not mark the host home'
  assert_grep 'subject=secondmate:rmate posture=disabled' "$w/m/state/hindsight-memory/declaration" \
    'shared remote proof did not identify its declaration subject'
  out=$(FM_FAKE_ON_MODE=unreachable rmem "$w" gate rmate claude 2>&1)
  rc=$?
  expect_code 255 "$rc" 'shared remote gate over a failed transport'
  assert_contains "$out" 'completion unknown' 'shared remote unknown completion not named'
  pass 'the shared declaration verifies and gates a remote secondmate on its own host'
}

test_seed_requires_declaration() {
  local w sub out
  w=$(new_world seed)
  mkdir -p "$w/h/projects"
  sub="$w/fresh-home"
  # A home that keeps no declaration file still needs one for a new secondmate.
  out=$(FM_HOME="$w/h" FM_SECONDMATE_CHARTER='memory test charter' "$ROOT/bin/fm-home-seed.sh" fresh "$sub" --no-projects 2>&1) \
    && fail "seed accepted a new secondmate in a home without declarations"
  assert_contains "$out" "declare secondmate fresh's memory posture" "seed refusal without a file not explained"
  assert_absent "$sub/.fm-secondmate-home" "refused seed created the home"
  out=$(mem "$w" seed-check rfresh remote 2>&1) && fail "remote seed-check accepted an undeclared secondmate"
  assert_contains "$out" 'placement=remote' "remote seed refusal did not name the placement"
  out=$(mem "$w" seed-check mate local 2>&1) || fail "seed-check refused a registered secondmate without a file"
  assert_contains "$out" 'SECONDMATE_MEMORY: WARNING:' "re-seed warning missing without a file"
  declare_mate "$w" 'other posture=disabled bank=none harnesses=none placement=local'
  out=$(FM_HOME="$w/h" FM_SECONDMATE_CHARTER='memory test charter' "$ROOT/bin/fm-home-seed.sh" fresh "$sub" --no-projects 2>&1) \
    && fail "seed accepted an undeclared new secondmate"
  assert_contains "$out" "declare secondmate fresh's memory posture" "seed refusal not explained"
  assert_absent "$sub/.fm-secondmate-home" "refused seed created the home"
  assert_no_grep '- fresh -' "$w/h/data/secondmates.md" "refused seed registered the route"
  # A re-seed of a registered secondmate only gets the notice.
  out=$(mem "$w" seed-check mate local 2>&1) || fail "seed-check refused a registered secondmate"
  assert_contains "$out" 'SECONDMATE_MEMORY:' "re-seed notice missing"
  printf 'fresh posture=disabled bank=none harnesses=none placement=remote\n' >>"$w/h/config/secondmate-memory"
  out=$(mem "$w" seed-check fresh local 2>&1) && fail "seed-check accepted a placement mismatch"
  assert_contains "$out" 'is being seeded local' "seed placement mismatch not named"
  sed -i.bak 's/^fresh .*/fresh posture=disabled bank=none harnesses=none placement=local/' "$w/h/config/secondmate-memory"
  FM_HOME="$w/h" FM_SECONDMATE_CHARTER='memory test charter' "$ROOT/bin/fm-home-seed.sh" fresh "$sub" --no-projects >/dev/null \
    || fail "seed refused a declared secondmate"
  assert_grep '- fresh -' "$w/h/data/secondmates.md" "declared seed did not register the route"
  pass "every new secondmate needs a declaration before seeding, with or without the file"
}

# claude_state <user-home> <json>: the Claude account's state file, which holds
# user-scope and per-project MCP servers.
claude_state() { printf '%s\n' "$2" >"$1/.claude.json"; }
HS_SERVER='{"type":"http","url":"https://hindsight.example.invalid/mcp/personal","headers":{"Authorization":"Bearer '"$TOKEN"'"}}'

test_recall_only_refuses_hindsight_mcp() {
  local w out
  w=$(new_world mcp)
  ready_host "$w" ",${RECALL_ONLY:1:-1}"
  declare_mate "$w" 'mate posture=recall-only bank=bank-good harnesses=claude,codex placement=local'
  mem "$w" check mate --offline >/dev/null || fail "a recall-only host with no MCP servers failed"
  # A user-scope Hindsight server shared with the primary keeps a retain tool.
  claude_state "$w/u" "{\"mcpServers\":{\"personal-memory\":$HS_SERVER,\"wiki\":{\"command\":\"wiki-mcp\"}}}"
  out=$(mem "$w" check mate --offline) && fail "recall-only passed with a Hindsight MCP server"
  assert_contains "$out" "fail mcp claude: Hindsight MCP server personal-memory from $w/u/.claude.json" "user-scope server not named"
  assert_not_contains "$out" 'wiki' "an unrelated server was reported"
  assert_not_contains "$out" 'example.invalid' "the server url was printed"
  no_secret "$out" "mcp check"
  out=$(mem "$w" gate mate claude "$w/m" 2>&1) && fail "gate launched a recall-only secondmate with a Hindsight MCP server"
  assert_contains "$out" 'fail mcp claude:' "gate refusal did not name the MCP server"
  assert_absent "$w/m/state/hindsight-memory/declaration" "refused gate wrote a marker"
  # A whole-server deny in the home's own settings removes it for this home only.
  mkdir -p "$w/m/.claude"
  printf '{"permissions":{"deny":["mcp__personal-memory__retain"]}}\n' >"$w/m/.claude/settings.local.json"
  mem "$w" check mate --offline >/dev/null && fail "denying only retain counted as removing the server"
  printf '{"permissions":{"deny":["mcp__personal-memory"]}}\n' >"$w/m/.claude/settings.local.json"
  out=$(mem "$w" check mate --offline) || fail "a denied server still refused: $out"
  assert_contains "$out" 'ok mcp claude: no Hindsight MCP server or plugin' "denied server not accepted"
  # Project-scope entries for the home or an ancestor, .mcp.json, and plugins count too.
  claude_state "$w/u" "{\"projects\":{\"$w\":{\"mcpServers\":{\"memory\":{\"command\":\"npx\",\"args\":[\"hindsight-mcp\"]}}}}}"
  out=$(mem "$w" check mate --offline) && fail "an ancestor project server passed"
  assert_contains "$out" 'Hindsight MCP server memory' "ancestor project server not named"
  assert_not_contains "$out" 'hindsight-mcp' "server args were printed"
  claude_state "$w/u" '{}'
  printf '{"mcpServers":{"hindsight":{"command":"x"}}}\n' >"$w/m/.mcp.json"
  mem "$w" check mate --offline >/dev/null && fail "a project .mcp.json server passed"
  rm -f "$w/m/.mcp.json"
  node -e 'const fs=require("fs");const p=process.argv[1];const s=JSON.parse(fs.readFileSync(p));s.enabledPlugins={"hindsight-memory@market":true};fs.writeFileSync(p,JSON.stringify(s))' "$w/u/.claude/settings.json"
  out=$(mem "$w" check mate --offline) && fail "an enabled Hindsight plugin passed"
  assert_contains "$out" 'Hindsight plugin hindsight-memory@market' "plugin not named"
  printf '{"enabledPlugins":{"hindsight-memory@market":false}}\n' >"$w/m/.claude/settings.local.json"
  mem "$w" check mate --offline >/dev/null || fail "a plugin switched off for the home still refused"
  # An unreadable state file cannot prove anything.
  printf '{"mcpServers": ' >"$w/u/.claude.json"
  out=$(mem "$w" check mate --offline) && fail "an invalid .claude.json passed"
  assert_contains "$out" "fail mcp claude: $w/u/.claude.json is unreadable" "invalid state file not named"
  claude_state "$w/u" '{}'
  # Codex: a Hindsight server in config.toml. Codex applies a project's
  # .codex/config.toml only once the user config trusts that project.
  mkdir -p "$w/u/.codex" "$w/m/.codex"
  printf '[mcp_servers.wiki]\ncommand = "wiki"\n\n[mcp_servers.recall_bank]\nurl = "https://hs.example.invalid/mcp/x"\n\n[mcp_servers.recall_bank.http_headers]\nX-Hindsight-Token = "%s"\n' "$TOKEN" >"$w/u/.codex/config.toml"
  out=$(mem "$w" check mate --offline) && fail "recall-only passed with a Codex Hindsight server"
  assert_contains "$out" "fail mcp codex: Hindsight MCP server recall_bank from $w/u/.codex/config.toml" "codex server not named"
  assert_not_contains "$out" 'example.invalid' "the codex server url was printed"
  no_secret "$out" "codex mcp check"
  printf '[mcp_servers.recall_bank]\nenabled = false\n' >"$w/m/.codex/config.toml"
  out=$(mem "$w" check mate --offline) && fail "an untrusted home's Codex override switched the server off"
  assert_contains "$out" "fail mcp codex: Hindsight MCP server recall_bank from $w/u/.codex/config.toml" "untrusted override not refused"
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$(cd "$w/m" && pwd -P)" >>"$w/u/.codex/config.toml"
  out=$(mem "$w" check mate --offline) || fail "a trusted home's Codex override still refused: $out"
  assert_contains "$out" 'ok mcp codex:' "trusted home's switched-off codex server not accepted"
  printf 'mcp_servers.other = { command = "hindsight" }\n' >"$w/m/.codex/config.toml"
  out=$(mem "$w" check mate --offline) && fail "an unread mcp_servers form passed"
  assert_contains "$out" "fail mcp codex: $w/m/.codex/config.toml is unreadable or not a form" "unread form not named"
  # A recall-and-retain secondmate may keep its MCP servers.
  rm -f "$w/m/.codex/config.toml"
  ready_host "$w"
  declare_mate "$w" 'mate posture=recall-and-retain bank=bank-good harnesses=claude,codex placement=local'
  out=$(mem "$w" check mate --offline) || fail "recall-and-retain was refused for an MCP server: $out"
  assert_not_contains "$out" ' mcp claude:' "recall-and-retain was checked for MCP servers"
  pass "recall-only refuses any Hindsight MCP server or plugin left available, without printing its definition"
}

test_disabled_refuses_hindsight_mcp() {
  local w out
  w=$(new_world mcp-disabled)
  declare_mate "$w" 'mate posture=disabled bank=none harnesses=none placement=local'
  mkdir -p "$w/u/.codex"
  printf '[mcp_servers.hindsight]\ncommand = "hs"\n' >"$w/u/.codex/config.toml"
  # A Claude secondmate never loads Codex's servers, but its own count.
  out=$(mem "$w" check mate --offline) || fail "a Codex server refused a Claude secondmate: $out"
  claude_state "$w/u" "{\"mcpServers\":{\"memory\":$HS_SERVER}}"
  out=$(mem "$w" check mate --offline) && fail "disabled passed with a Claude Hindsight MCP server"
  assert_contains "$out" 'fail mcp claude: Hindsight MCP server memory' "disabled Claude server not named"
  no_secret "$out" "disabled mcp check"
  # A Codex secondmate: no runtime at all, yet the MCP server alone is a retain path.
  printf 'codex\n' >"$w/h/config/secondmate-harness"
  out=$(mem "$w" check mate --offline) && fail "disabled passed with a Codex Hindsight MCP server"
  assert_contains "$out" 'fail mcp codex: Hindsight MCP server hindsight' "disabled Codex server not named"
  assert_not_contains "$out" 'mcp claude' "a Codex secondmate was checked for Claude servers"
  out=$(mem "$w" gate mate codex "$w/m" 2>&1) && fail "gate launched a disabled secondmate with a Hindsight MCP server"
  printf '[mcp_servers.hindsight]\nenabled = false\n' >"$w/u/.codex/config.toml"
  mem "$w" check mate --offline >/dev/null || fail "a disabled server still refused"
  pass "disabled refuses a Hindsight MCP server for the harness it runs, even with no runtime installed"
}

test_spawn_gate_and_launch_env() {
  local w sub fakebin log out
  w=$(new_world spawn)
  sub="$w/sub"
  mkdir -p "$w/h/projects" "$sub/data" "$sub/state" "$sub/config" "$sub/projects"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' >"$sub/.gitignore"
  git -C "$sub" init -q -b main
  mark_firstmate_home "$sub"
  printf 'smem\n' >"$sub/.fm-secondmate-home"
  printf '# Charter\n\nHandled work.\n' >"$sub/data/charter.md"
  sub=$(cd "$sub" && pwd -P)
  printf -- '- smem - memory spawn test (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$sub" >"$w/h/data/secondmates.md"
  install_runtime "$w/u"
  register_hooks "$w/u" codex
  write_config "$w/u" "{\"serverMode\":\"self-hosted\",\"apiUrl\":\"http://127.0.0.1:1\",\"apiToken\":\"$TOKEN\",\"optInOnly\":true,\"resolveWorktrees\":false,\"mapPathToBank\":{\"$sub\":\"bank-good\"},\"retainSessions\":true}"
  fakebin=$(make_fake_tmux "$w/fake")
  log="$w/fake/tmux.log"
  spawn() {
    PATH="$fakebin:$PATH" HOME="$w/u" FM_HOME="$w/h" FM_FAKE_TMUX_LOG="$log" \
      FM_FAKE_TMUX_CAPTURE="$w/fake/pane.txt" "$ROOT/bin/fm-spawn.sh" smem codex --secondmate
  }
  # Refused before any endpoint or record when the host contradicts the declaration.
  declare_mate "$w" 'smem posture=recall-only bank=bank-good harnesses=codex placement=local'
  : >"$log"
  out=$(spawn 2>&1) && fail "spawn launched a secondmate whose host would retain"
  assert_contains "$out" 'launch refused' "spawn refusal not stated"
  assert_absent "$w/h/state/smem.meta" "refused spawn recorded the secondmate"
  assert_no_grep 'new-window' "$log" "refused spawn opened an endpoint"
  # A passing gate launches with the secondmate's own diagnostic log.
  declare_mate "$w" 'smem posture=recall-and-retain bank=bank-good harnesses=codex placement=local'
  out=$(spawn 2>&1) || fail "spawn refused a ready declared secondmate: $out"
  assert_grep "HINDSIGHT_DIAG_FILE=" "$log" "launch did not carry the secondmate's diagnostic log"
  assert_grep "$sub/state/hindsight-memory/diag.jsonl" "$log" "launch pointed the diagnostic log elsewhere"
  no_secret "$(cat "$log")" "spawn launch"
  pass "fm-spawn refuses a contradicted declaration and launches a declared secondmate with its own event log"
}

test_spawn_undeclared_launch_unchanged() {
  local w sub fakebin log
  w=$(new_world spawn-undeclared)
  sub="$w/sub"
  mkdir -p "$w/h/projects" "$sub/data" "$sub/state" "$sub/config" "$sub/projects"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' >"$sub/.gitignore"
  git -C "$sub" init -q -b main
  mark_firstmate_home "$sub"
  printf 'plain\n' >"$sub/.fm-secondmate-home"
  printf '# Charter\n\nHandled work.\n' >"$sub/data/charter.md"
  sub=$(cd "$sub" && pwd -P)
  printf -- '- plain - undeclared spawn test (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$sub" >"$w/h/data/secondmates.md"
  fakebin=$(make_fake_tmux "$w/fake")
  log="$w/fake/tmux.log"
  PATH="$fakebin:$PATH" HOME="$w/u" FM_HOME="$w/h" FM_FAKE_TMUX_LOG="$log" \
    FM_FAKE_TMUX_CAPTURE="$w/fake/pane.txt" "$ROOT/bin/fm-spawn.sh" plain codex --secondmate >/dev/null 2>&1 \
    || fail "an undeclared secondmate no longer spawns"
  assert_grep 'kind=secondmate' "$w/h/state/plain.meta" "undeclared spawn did not record the secondmate"
  assert_no_grep 'HINDSIGHT_DIAG_FILE' "$log" "an undeclared secondmate's launch changed"
  pass "an undeclared secondmate's launch carries no memory setting"
}

fm_test_run \
  test_schema_validation \
  test_undeclared_secondmates_unchanged \
  test_recall_and_retain_both_harnesses \
  test_recall_only_enforced \
  test_disabled_is_inert \
  test_missing_pieces_refused \
  test_connectivity_probe \
  test_verify_events \
  test_remote_route \
  test_shared_declaration_remote_route \
  test_seed_requires_declaration \
  test_recall_only_refuses_hindsight_mcp \
  test_disabled_refuses_hindsight_mcp \
  test_spawn_gate_and_launch_env \
  test_spawn_undeclared_launch_unchanged
