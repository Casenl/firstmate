#!/usr/bin/env bash
# tests/fm-hindsight-memory.test.sh - shared Hindsight declaration and gates.
# Uses only a stand-in runtime and a loopback read-only recall server; it never
# reads the operator's Hindsight setup or mutates a live service.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-hindsight-memory)
TOKEN='test-hindsight-token-never-print'
SERVER_PID=
trap '[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true; fm_test_cleanup' EXIT
command -v node >/dev/null 2>&1 || { echo '1..0 # SKIP node is not installed'; exit 0; }

new_world() { # <name>
  local w="$TMP_ROOT/$1"
  mkdir -p "$w/u/.hindsight/coding-agents/dist" "$w/u/.claude" "$w/u/.codex" \
    "$w/h/config" "$w/h/data" "$w/h/state" "$w/repo" "$w/wt"
  printf '{"name":"@vectorize-io/hindsight-coding-agents","version":"0.9.1"}\n' \
    >"$w/u/.hindsight/coding-agents/package.json"
  for h in claude codex; do
    printf '// fixture\n' >"$w/u/.hindsight/coding-agents/dist/$h-sessionstart-hook.js"
    printf '// fixture\n' >"$w/u/.hindsight/coding-agents/dist/$h-hook.js"
    printf '// fixture\n' >"$w/u/.hindsight/coding-agents/dist/$h-stop-hook.js"
  done
  printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-sessionstart-hook.js"}]}],"UserPromptSubmit":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-hook.js"}]}],"Stop":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-stop-hook.js"}]}]}}\n' \
    "$w/u" "$w/u" "$w/u" >"$w/u/.claude/settings.json"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-sessionstart-hook.js"}]}],"UserPromptSubmit":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-hook.js"}]}],"Stop":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-stop-hook.js"}]}]}}\n' \
    "$w/u" "$w/u" "$w/u" >"$w/u/.codex/hooks.json"
  git -C "$w/repo" init -q -b main
  printf 'fixture\n' >"$w/repo/readme"
  git -C "$w/repo" add readme
  git -C "$w/repo" -c user.name=Test -c user.email=test@example.invalid commit -qm init
  git -C "$w/repo" worktree add -q -b task "$w/wt"
  printf '%s\n' "$w"
}

memory() { # <world> <args...>
  local w=$1
  shift
  HOME="$w/u" FM_HOME="$w/h" "$ROOT/bin/fm-hindsight-memory.sh" "$@"
}

declare_ready_project() { # <world> [posture]
  local w=$1 posture=${2:-recall-only}
  case "$posture" in
  recall-only)
    printf 'project:repo posture=recall-only bank=bank-good harnesses=claude,codex cadence=session retain=none seed=off\n' >"$w/h/config/hindsight-memory"
    ;;
  recall-and-retain)
    printf 'project:repo posture=recall-and-retain bank=bank-good harnesses=claude,codex cadence=session retain=stop seed=off\n' >"$w/h/config/hindsight-memory"
    ;;
  esac
}

write_ready_config() { # <world> <api-url> [extra-top-level]
  local w=$1 url=$2 extra=${3:-}
  printf '{"serverMode":"self-hosted","apiUrl":"%s","apiToken":"%s","optInOnly":true,"resolveWorktrees":true,"mapPathToBank":{"%s/repo":"bank-good"},"autoInject":"recall","autoInjectEveryTurns":0,"retainSessions":false,"writeTools":false,"autoSeed":false,"manageBankConfig":false,"codebaseSurvey":false,"gitIngest":"none"%s}\n' \
    "$url" "$TOKEN" "$w" "$extra" >"$w/u/.hindsight/coding-agent.json"
}

test_schema_and_explicit_intake() {
  local w out rc line
  w=$(new_world schema)
  out=$(memory "$w" project-seed-check repo 2>&1)
  rc=$?
  expect_code 1 "$rc" 'undeclared project intake'
  assert_contains "$out" 'declare project:repo' 'intake refusal did not name the subject'
  printf '%s\n' \
    'home posture=disabled bank=none harnesses=none cadence=none retain=none seed=off' \
    'project:repo posture=recall-only bank=bank-good harnesses=codex,claude cadence=session retain=none seed=off' \
    'secondmate:mate posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=remote' \
    >"$w/h/config/hindsight-memory"
  memory "$w" validate >/dev/null || fail 'valid shared declaration rejected'
  out=$(memory "$w" show project:repo) || fail 'show rejected valid project'
  assert_contains "$out" 'harnesses=claude,codex cadence=session retain=none seed=off' 'show did not normalize harnesses'
  for line in \
    'project:repo posture=recall-only bank=b harnesses=claude cadence=prompt retain=none seed=off|active cadence must be session' \
    'project:repo posture=recall-only bank=b harnesses=claude cadence=session retain=stop seed=off|recall-only needs retain=none seed=off' \
    'project:repo posture=recall-only bank=b harnesses=claude cadence=session retain=none seed=on|recall-only needs retain=none seed=off' \
    'home posture=disabled bank=none harnesses=none cadence=none retain=none seed=on|disabled needs' \
    'home posture=recall-and-retain bank=b harnesses=claude cadence=prompt retain=none seed=off|needs retain=stop' \
    'project:repo posture=recall-only bank=b harnesses=pi cadence=session retain=none seed=off|harnesses must be'; do
    printf '%s\n' "${line%%|*}" >"$w/h/config/hindsight-memory"
    out=$(memory "$w" validate 2>&1) && fail "malformed declaration passed: ${line%%|*}"
    assert_contains "$out" "${line#*|}" "wrong schema error for ${line%%|*}"
  done
  declare_ready_project "$w"
  printf 'mate posture=disabled bank=none harnesses=none placement=local\n' >"$w/h/config/secondmate-memory"
  out=$(memory "$w" validate 2>&1) && fail 'two declaration owners were merged'
  assert_contains "$out" 'both present' 'dual-owner refusal missing'
  out=$(memory "$w" status 2>&1) && fail 'status hid a contradictory declaration owner'
  assert_contains "$out" 'both present' 'status did not propagate the declaration failure'
  pass 'shared schema requires an explicit project posture and refuses contradictory owners'
}

test_exact_worktree_and_strict_recall_only() {
  local w out
  w=$(new_world strict)
  declare_ready_project "$w"
  write_ready_config "$w" 'http://127.0.0.1:1'
  out=$(memory "$w" project-check repo "$w/wt" claude --offline) || fail "ready worktree failed: $out"
  assert_contains "$out" 'ok bank claude: bank-good via mapPathToBank' 'exact bank was not proven'
  assert_contains "$out" 'autoInject:recall' 'recall injection mode was not proven'
  assert_contains "$out" 'autoInjectEveryTurns:0 with post-compaction reinjection' 'worker cadence was not proven'
  assert_contains "$out" 'gitIngest:none' 'git ingestion prohibition was not proven'
  assert_contains "$out" 'codebaseSurvey:false' 'survey prohibition was not proven'
  assert_contains "$out" 'writeTools:false' 'write tools were not prohibited'
  cp "$w/u/.claude/settings.json" "$w/u/.claude/settings.full.json"
  node -e 'const fs=require("fs"),p=process.argv[1],v=JSON.parse(fs.readFileSync(p));delete v.hooks.Stop;fs.writeFileSync(p,JSON.stringify(v))' \
    "$w/u/.claude/settings.json"
  out=$(memory "$w" project-check repo "$w/wt" claude --offline 2>&1) && fail 'active native posture accepted a missing Stop hook'
  assert_contains "$out" "lacks the runtime's Stop hook" 'missing Stop lifecycle boundary was not refused'
  mv "$w/u/.claude/settings.full.json" "$w/u/.claude/settings.json"
  sed -i.bak 's/"codebaseSurvey":false/"codebaseSurvey":true/; s/"gitIngest":"none"/"gitIngest":"full"/' "$w/u/.hindsight/coding-agent.json"
  out=$(memory "$w" project-check repo "$w/wt" claude --offline 2>&1) && fail 'recall-only accepted survey and git ingestion'
  assert_contains "$out" 'codebaseSurvey is true' 'survey write was not refused'
  assert_contains "$out" 'gitIngest is full' 'git ingestion was not refused'
  write_ready_config "$w" 'http://127.0.0.1:1'
  sed -i.bak 's/bank-good/bank-other/' "$w/u/.hindsight/coding-agent.json"
  out=$(memory "$w" project-check repo "$w/wt" claude --offline 2>&1) && fail 'wrong worktree bank passed'
  assert_contains "$out" 'declared bank-good' 'wrong-bank refusal omitted the declaration'
  assert_not_contains "$out" "$TOKEN" 'strict verifier printed a credential'
  pass 'the actual worktree must resolve to the exact bank with every recall-only write path disabled'
}

test_mcp_retain_exposure() {
  local w out native
  w=$(new_world mcp)
  declare_ready_project "$w"
  write_ready_config "$w" 'http://127.0.0.1:1'
  native="$w/u/.hindsight/coding-agents/dist/mcp-server.js"
  printf '// fixture\n' >"$native"
  printf '[mcp_servers.hindsight]\ncommand = "node"\nargs = ["%s"]\n' "$native" >"$w/u/.codex/config.toml"
  memory "$w" project-check repo "$w/wt" codex --offline >/dev/null || fail 'read-only native MCP was refused'
  printf '[mcp_servers.hindsight]\ncommand = "custom-hindsight"\n' >"$w/u/.codex/config.toml"
  out=$(memory "$w" project-check repo "$w/wt" codex --offline 2>&1) && fail 'unproved retain-capable MCP passed'
  assert_contains "$out" 'Hindsight MCP server hindsight' 'MCP retain path was not named'
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  printf '[mcp_servers.hindsight]\ncommand = "node"\nargs = ["%s"]\n' "$native" >"$w/u/.codex/config.toml"
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) && fail 'disabled accepted a native MCP server'
  assert_contains "$out" 'Hindsight MCP server hindsight' 'disabled MCP refusal missing'
  pass 'only the native read-only MCP posture is accepted, and disabled exposes no MCP path'
}

start_recall_server() { # <world>
  local w=$1
  # JavaScript template expression below is not shell expansion.
  # shellcheck disable=SC2016
  node -e '
const http = require("http"), fs = require("fs");
const [portFile, logFile, token] = process.argv.slice(1);
const server = http.createServer((req, res) => {
  let body = "";
  req.on("data", chunk => body += chunk);
  req.on("end", () => {
    fs.appendFileSync(logFile, `${req.method} ${req.url} ${req.headers.authorization === "Bearer " + token ? "auth-ok" : "auth-bad"}\n`);
    res.writeHead(200, {"content-type":"application/json"});
    res.end(JSON.stringify({results:[{text:"historical fixture fact"}]}));
  });
});
server.listen(0, "127.0.0.1", () => fs.writeFileSync(portFile, String(server.address().port)));
' "$w/port" "$w/requests" "$TOKEN" &
  SERVER_PID=$!
  for _ in $(seq 1 100); do [ -s "$w/port" ] && return 0; sleep 0.02; done
  return 1
}

test_codex_parent_recall_is_read_only() {
  local w port out
  w=$(new_world codex-parent)
  declare_ready_project "$w"
  start_recall_server "$w" || fail 'recall server did not start'
  port=$(cat "$w/port")
  write_ready_config "$w" "http://127.0.0.1:$port"
  printf 'Implement the declared task.\n' >"$w/brief"
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/brief" "$w/context" "$w/proof") || fail "Codex parent recall failed: $out"
  assert_grep 'POST /v1/default/banks/bank-good/memories/recall auth-ok' "$w/requests" 'recall used another endpoint or no auth'
  [ "$(wc -l <"$w/requests" | tr -d ' ')" = 1 ] || fail 'parent recall made more than one request'
  assert_grep 'historical fixture fact' "$w/context" 'recalled observation was not delivered'
  assert_grep 'mechanism=parent-recall' "$w/proof" 'parent mechanism proof missing'
  assert_grep 'bank=bank-good' "$w/proof" 'parent proof names another bank'
  [ "$(stat -c %a "$w/context" 2>/dev/null || stat -f %Lp "$w/context")" = 600 ] || fail 'recalled context is not private'
  [ "$(stat -c %a "$w/proof" 2>/dev/null || stat -f %Lp "$w/proof")" = 600 ] || fail 'recall proof is not private'
  assert_not_contains "$out$(cat "$w/context")$(cat "$w/proof")" "$TOKEN" 'parent recall exposed the credential'
  kill "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=
  declare_ready_project "$w" recall-and-retain
  write_ready_config "$w" "http://127.0.0.1:$port" ',"retainSessions":true'
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/brief" "$w/context" "$w/proof" 2>&1) && fail 'Codex worker accepted retain=stop without trusted hooks'
  assert_contains "$out" 'retain=stop cannot be proved' 'Codex retain boundary refusal missing'
  pass 'pane-backed Codex gets one read-only recall and cannot claim Stop retention'
}

test_migration_disabled_and_compaction_evidence() {
  local w out rc
  w=$(new_world migration)
  out=$(memory "$w" home-gate codex "$w/h" 2>&1)
  rc=$?
  expect_code 3 "$rc" 'undeclared existing home'
  assert_contains "$out" 'MIGRATION' 'existing home did not receive a migration diagnostic'
  printf 'home posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'an existing shared declaration silently accepted an unknown project worktree'
  assert_contains "$out" 'project:repo has no config/hindsight-memory declaration' 'unknown-worktree refusal did not name the missing owner record'
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  rm -rf "$w/u/.hindsight/coding-agents" "$w/u/.claude" "$w/u/.codex"
  memory "$w" worker-gate repo "$w/wt" pi "$w/repo/readme" "$w/context" "$w/proof" >/dev/null \
    || fail 'explicit disabled posture did not permit a non-memory harness'
  assert_absent "$w/context" 'disabled gate left a context file'
  declare_ready_project "$w"
  write_ready_config "$w" 'http://127.0.0.1:1'
  printf '%s\n' \
    '{"ts":"2026-12-03T00:00:00Z","event":"session_start","bank":"bank-good"}' \
    '{"ts":"2026-12-03T00:00:01Z","event":"session_compacted","bank":"bank-good"}' \
    '{"ts":"2026-12-03T00:00:02Z","event":"inject_recall","bank":"bank-good"}' \
    '{"ts":"2026-12-03T00:00:03Z","event":"retain_disabled","bank":"bank-good"}' \
    >"$w/events.jsonl"
  out=$(memory "$w" worker-verify repo claude "$w/events.jsonl") || fail "compaction evidence failed: $out"
  assert_contains "$out" 'compacted=1' 'post-compaction evidence was not counted'
  printf '%s\n' '{"ts":"2026-12-03T00:00:04Z","event":"retain_failed","bank":"bank-good"}' >>"$w/events.jsonl"
  out=$(memory "$w" worker-verify repo claude "$w/events.jsonl" 2>&1) && fail 'failed retain attempt passed recall-only verification'
  assert_contains "$out" 'failed memory lifecycle event' 'failed write attempt was not surfaced'
  pass 'undeclared homes migrate without writes, disabled is explicit, and compaction evidence is attributable'
}

test_inherited_change_is_regated() {
  local w child out rc
  w="$TMP_ROOT/inherited"
  child="$w/mate"
  mkdir -p "$w/home/config" "$w/home/data" "$w/home/state" \
    "$child/bin" "$child/config" "$child/data" "$child/state" "$child/projects"
  printf '# Firstmate fixture\n' >"$child/AGENTS.md"
  printf 'mate\n' >"$child/.fm-secondmate-home"
  printf 'secondmate:mate posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=local\n' \
    >"$w/home/config/hindsight-memory"
  {
    printf 'window=fm-mate\n'
    printf 'kind=secondmate\n'
    printf 'harness=codex\n'
    printf 'home=%s\n' "$child"
  } >"$w/home/state/mate.meta"
  printf -- '- mate - fixture (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$child" \
    >"$w/home/data/secondmates.md"
  printf '#!/usr/bin/env bash\nprintf "%s\\n" "$*" >"%s"\nexit 1\n' '%s' "$w/gate.log" \
    >"$child/bin/fm-hindsight-memory.sh"
  chmod +x "$child/bin/fm-hindsight-memory.sh"
  out=$(FM_HOME="$w/home" FM_ROOT_OVERRIDE="$ROOT" FM_INHERITABLE_CONFIG=hindsight-memory \
    "$ROOT/bin/fm-config-push.sh" 2>&1)
  rc=$?
  expect_code 1 "$rc" 'inherited declaration gate refusal'
  assert_grep 'home-gate codex' "$w/gate.log" 'config push did not rerun the home gate'
  assert_contains "$out" 'hindsight-memory: check failed after inheritance' 'regate failure was not surfaced'
  assert_grep 'secondmate:mate posture=disabled' "$child/config/hindsight-memory" 'declaration was not inherited byte-for-byte'
  pass 'an inherited memory declaration change is not converged until the child home gate passes'
}

fm_test_run \
  test_schema_and_explicit_intake \
  test_exact_worktree_and_strict_recall_only \
  test_mcp_retain_exposure \
  test_codex_parent_recall_is_read_only \
  test_migration_disabled_and_compaction_evidence \
  test_inherited_change_is_regated
