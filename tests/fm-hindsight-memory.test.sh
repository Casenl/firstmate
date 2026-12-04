#!/usr/bin/env bash
# tests/fm-hindsight-memory.test.sh - shared Hindsight declaration and gates.
# Uses only a stand-in runtime and a loopback read-only recall server; it never
# reads the operator's Hindsight setup or mutates a live service.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-hindsight-memory)
TOKEN='test-hindsight-token-never-print'
SERVER_PID=
trap '[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true; fm_test_cleanup' EXIT
command -v node >/dev/null 2>&1 || { echo '1..0 # SKIP node is not installed'; exit 0; }

install_runtime() { # <user-home> [claude-config-dir]
  local u=$1 cc=${2:-$1/.claude}
  mkdir -p "$u/.hindsight/coding-agents/dist" "$cc" "$u/.codex"
  printf '{"name":"@vectorize-io/hindsight-coding-agents","version":"0.9.1"}\n' \
    >"$u/.hindsight/coding-agents/package.json"
  for h in claude codex; do
    printf '// fixture\n' >"$u/.hindsight/coding-agents/dist/$h-sessionstart-hook.js"
    printf '// fixture\n' >"$u/.hindsight/coding-agents/dist/$h-hook.js"
    printf '// fixture\n' >"$u/.hindsight/coding-agents/dist/$h-stop-hook.js"
  done
  printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-sessionstart-hook.js"}]}],"UserPromptSubmit":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-hook.js"}]}],"Stop":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/claude-stop-hook.js"}]}]}}\n' \
    "$u" "$u" "$u" >"$cc/settings.json"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-sessionstart-hook.js"}]}],"UserPromptSubmit":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-hook.js"}]}],"Stop":[{"hooks":[{"command":"node %s/.hindsight/coding-agents/dist/codex-stop-hook.js"}]}]}}\n' \
    "$u" "$u" "$u" >"$u/.codex/hooks.json"
}

new_world() { # <name>
  local w="$TMP_ROOT/$1"
  mkdir -p "$w/h/config" "$w/h/data" "$w/h/state" "$w/repo" "$w/wt"
  install_runtime "$w/u"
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
  HOME="$w/u" CLAUDE_CONFIG_DIR="${TEST_CLAUDE_CONFIG_DIR:-}" CODEX_HOME='' HINDSIGHT_CONFIG='' \
    FM_HOME="$w/h" "$ROOT/bin/fm-hindsight-memory.sh" "$@"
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

write_ready_config() { # <world> <api-url> [extra-top-level] [user-home] [repo]
  local w=$1 url=$2 extra=${3:-} u=${4:-$1/u} repo=${5:-$1/repo}
  printf '{"serverMode":"self-hosted","apiUrl":"%s","apiToken":"%s","optInOnly":true,"resolveWorktrees":true,"mapPathToBank":{"%s":"bank-good"},"autoInject":"recall","autoInjectEveryTurns":0,"retainSessions":false,"writeTools":false,"autoSeed":false,"manageBankConfig":false,"codebaseSurvey":false,"gitIngest":"none"%s}\n' \
    "$url" "$TOKEN" "$repo" "$extra" >"$u/.hindsight/coding-agent.json"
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

test_same_uid_homes_bind_distinct_profiles() {
  local w out h default_before
  w=$(new_world profiles)
  write_ready_config "$w" 'http://127.0.0.1:1'
  default_before=$(cat "$w/u/.hindsight/coding-agent.json")
  mkdir -p "$w/profiles"
  for h in a b; do
    sed "s/bank-good/bank-$h/" "$w/u/.hindsight/coding-agent.json" >"$w/profiles/$h.json"
    mkdir -p "$w/home-$h/config"
    printf 'project:repo posture=recall-only bank=bank-%s harnesses=claude,codex cadence=session retain=none seed=off\n' "$h" \
      >"$w/home-$h/config/hindsight-memory"
    printf '%s\n' "$w/profiles/$h.json" >"$w/home-$h/config/hindsight-profile"
  done
  for h in a b; do
    out=$(HOME="$w/u" CLAUDE_CONFIG_DIR='' CODEX_HOME='' HINDSIGHT_CONFIG='' FM_HOME="$w/home-$h" \
      "$ROOT/bin/fm-hindsight-memory.sh" project-check repo "$w/wt" claude --offline 2>&1) ||
      fail "home $h did not verify against its own profile: $out"
    assert_contains "$out" "ok bank claude: bank-$h via mapPathToBank" "home $h did not resolve its own bank"
    assert_not_contains "$out" "$TOKEN" 'profile binding printed a credential'
    out=$(HOME="$w/u" HINDSIGHT_CONFIG='' FM_HOME="$w/home-$h" "$ROOT/bin/fm-hindsight-memory.sh" profile) ||
      fail "home $h profile did not resolve"
    assert_equals "$w/profiles/$h.json" "$out" "home $h did not bind its declared profile"
  done
  printf '%s\n' "$w/profiles/b.json" >"$w/home-a/config/hindsight-profile"
  out=$(HOME="$w/u" CLAUDE_CONFIG_DIR='' CODEX_HOME='' HINDSIGHT_CONFIG='' FM_HOME="$w/home-a" \
    "$ROOT/bin/fm-hindsight-memory.sh" project-check repo "$w/wt" claude --offline 2>&1) &&
    fail 'a home verified against another home profile'
  assert_contains "$out" 'declared bank-a' 'cross-home profile refusal omitted the declaration'
  for bad in "$w/profiles/missing.json" 'profiles/a.json'; do
    printf '%s\n' "$bad" >"$w/home-a/config/hindsight-profile"
    out=$(HOME="$w/u" HINDSIGHT_CONFIG='' FM_HOME="$w/home-a" "$ROOT/bin/fm-hindsight-memory.sh" profile 2>&1) &&
      fail "an unresolvable profile binding was accepted: $bad"
    assert_contains "$out" 'config/hindsight-profile' 'unresolvable profile refusal did not name the binding'
    HOME="$w/u" HINDSIGHT_CONFIG='' FM_HOME="$w/home-a" "$ROOT/bin/fm-hindsight-memory.sh" \
      project-check repo "$w/wt" claude --offline >/dev/null 2>&1 && fail "a gate ran with an unresolvable profile: $bad"
  done
  assert_equals "$default_before" "$(cat "$w/u/.hindsight/coding-agent.json")" 'the shared default profile was modified'
  pass 'homes under one Unix account bind distinct declared profiles and banks and refuse an unresolvable binding'
}

test_mcp_retain_exposure() {
  local w out native
  w=$(new_world mcp)
  declare_ready_project "$w"
  write_ready_config "$w" 'http://127.0.0.1:1'
  native="$w/u/.hindsight/coding-agents/dist/mcp-server.js"
  printf '// fixture\n' >"$native"
  printf '[mcp_servers.hindsight]\ncommand = "node"\nargs = ["%s"]\n' "$native" >"$w/u/.codex/config.toml"
  out=$(memory "$w" project-check repo "$w/wt" codex --offline 2>&1) && fail 'recall-only accepted a native Hindsight MCP server'
  assert_contains "$out" 'Hindsight MCP server hindsight' 'native MCP retain path was not named'
  printf '[mcp_servers.hindsight]\ncommand = "custom-hindsight"\n' >"$w/u/.codex/config.toml"
  out=$(memory "$w" project-check repo "$w/wt" codex --offline 2>&1) && fail 'unproved retain-capable MCP passed'
  assert_contains "$out" 'Hindsight MCP server hindsight' 'MCP retain path was not named'
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) && fail 'disabled accepted a user-scope Codex MCP server'
  assert_contains "$out" 'Hindsight MCP server hindsight' 'disabled MCP refusal missing'
  pass 'no Hindsight MCP server is accepted for a non-retaining subject'
}

# A worker of a dual-harness project loads only its own harness, so the other
# harness's MCP servers and hooks must not refuse it; coverage still holds.
test_worker_gate_checks_only_launching_harness() {
  local w out
  w=$(new_world worker-harness)
  declare_ready_project "$w"
  write_ready_config "$w" 'http://127.0.0.1:1'
  printf '[mcp_servers.hindsight]\ncommand = "custom-hindsight"\n' >"$w/u/.codex/config.toml"
  rm -f "$w/u/.codex/hooks.json"
  out=$(memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) ||
    fail "a Claude worker was refused for Codex-only MCP and hook config: $out"
  out=$(memory "$w" project-check repo "$w/wt" claude --offline 2>&1) &&
    fail 'the declared-project check stopped covering every declared harness'
  printf 'project:repo posture=recall-only bank=bank-good harnesses=codex cadence=session retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  out=$(memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'a Claude worker launched for a Codex-only declaration'
  assert_contains "$out" 'covers only codex' 'undeclared-harness refusal missing'
  pass 'a worker gate verifies only the launching harness and still enforces declared coverage'
}

# A pane-backed Codex worker turns off exactly the Hindsight servers of its
# selected account with per-launch overrides; the gate verifies that same list.
test_codex_worker_mcp_override_scope() {
  local w out
  w=$(new_world codex-override)
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  rm -rf "$w/u/.hindsight/coding-agents"
  printf '[mcp_servers.hindsight]\ncommand = "hindsight-mcp"\n\n[mcp_servers.docs]\ncommand = "docs-mcp"\n' >"$w/u/.codex/config.toml"
  out=$(memory "$w" codex-mcp-off repo "$w/wt") || fail 'override listing failed'
  assert_equals 'hindsight' "$out" 'override list must name exactly the Hindsight server'
  out=$(memory "$w" codex-mcp-off undeclared "$w/wt") || fail 'override listing failed for an undeclared project'
  assert_equals '' "$out" 'an undeclared project must keep its existing Codex servers'
  out=$(FM_HINDSIGHT_CODEX_MCP_OFF=hindsight memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) ||
    fail "the verified override did not satisfy the disabled posture: $out"
  out=$(FM_HINDSIGHT_CODEX_MCP_OFF='hindsight docs' memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'an override disabling an unrelated server was accepted'
  assert_contains "$out" 'docs, which is not a configured Hindsight MCP server' 'unrelated override refusal missing'
  out=$(FM_HINDSIGHT_CODEX_MCP_OFF=hindsight memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'a Codex override was accepted for a Claude worker'
  assert_contains "$out" 'apply only to a Codex worker' 'cross-harness override refusal missing'
  pass 'Codex workers disable exactly their Hindsight MCP servers, and the gate verifies that scope'
}

# A user-scope Claude MCP server on the selected account must not make a
# disabled project's isolated worker unlaunchable; the deny lands only in that
# worker's own gitignored settings, beside what was already there.
test_disabled_claude_worker_denies_user_mcp() {
  local w acct out before
  w=$(new_world mcp-deny)
  acct="$w/account"
  mkdir -p "$acct" "$w/wt/.claude"
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  rm -rf "$w/u/.hindsight/coding-agents"
  printf '{"mcpServers":{"hindsight-notes":{"command":"hindsight-mcp"}}}\n' >"$acct/.claude.json"
  printf '{"model":"keep","permissions":{"deny":["Bash(rm:*)"]}}\n' >"$w/wt/.claude/settings.local.json"
  before=$(cat "$acct/.claude.json")
  out=$(memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) ||
    fail "the ambient account without the server was refused: $out"
  assert_not_contains "$(cat "$w/wt/.claude/settings.local.json")" 'mcp__hindsight-notes' \
    'a deny was derived from an account the worker does not use'
  out=$(TEST_CLAUDE_CONFIG_DIR="$acct" memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) ||
    fail "disabled Claude worker with a user-scope MCP server was refused: $out"
  node -e '
const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const deny = s.permissions.deny;
if (s.model !== "keep") throw new Error("unrelated setting lost");
if (!deny.includes("Bash(rm:*)")) throw new Error("existing deny lost");
if (!deny.includes("mcp__hindsight-notes")) throw new Error("server not denied");
' "$w/wt/.claude/settings.local.json" || fail 'worker settings did not carry the deny beside existing settings'
  assert_equals "$before" "$(cat "$acct/.claude.json")" 'the selected account user config was modified'
  assert_absent "$w/context" 'disabled gate left a context file'
  pass 'a disabled Claude worker denies the selected account user MCP server in its own settings only'
}

test_tracked_worker_settings_are_not_rewritten() {
  local w acct out before
  w=$(new_world mcp-tracked)
  acct="$w/account"
  mkdir -p "$acct" "$w/wt/.claude"
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  rm -rf "$w/u/.hindsight/coding-agents"
  printf '{"mcpServers":{"hindsight-notes":{"command":"hindsight-mcp"}}}\n' >"$acct/.claude.json"
  printf '{"model":"tracked"}\n' >"$w/wt/.claude/settings.local.json"
  git -C "$w/wt" add -f .claude/settings.local.json
  git -C "$w/wt" -c user.name=Test -c user.email=test@example.invalid commit -qm tracked
  before=$(cat "$w/wt/.claude/settings.local.json")
  out=$(TEST_CLAUDE_CONFIG_DIR="$acct" memory "$w" worker-gate repo "$w/wt" claude "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'a tracked project settings file was rewritten to pass the gate'
  assert_contains "$out" 'Hindsight MCP server hindsight-notes' 'tracked-settings refusal did not name the server'
  assert_equals "$before" "$(cat "$w/wt/.claude/settings.local.json")" 'tracked project settings were modified'
  pass 'a tracked worker settings file is never rewritten; the gate keeps its actionable refusal'
}

start_recall_server() { # <world>
  local w=$1
  # JavaScript template expression below is not shell expansion.
  # shellcheck disable=SC2016
  node -e '
const http = require("http"), fs = require("fs");
const [portFile, logFile, token, queryFile] = process.argv.slice(1);
const server = http.createServer((req, res) => {
  let body = "";
  req.on("data", chunk => body += chunk);
  req.on("end", () => {
    fs.appendFileSync(logFile, `${req.method} ${req.url} ${req.headers.authorization === "Bearer " + token ? "auth-ok" : "auth-bad"}\n`);
    try { fs.writeFileSync(queryFile, JSON.parse(body).query); } catch {}
    res.writeHead(200, {"content-type":"application/json"});
    res.end(JSON.stringify({results:[{text:"historical fixture fact"}]}));
  });
});
server.listen(0, "127.0.0.1", () => fs.writeFileSync(portFile, String(server.address().port)));
' "$w/port" "$w/requests" "$TOKEN" "$w/query" &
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
  local w out rc nonode tool h
  w=$(new_world migration)
  out=$(memory "$w" home-gate codex "$w/h" 2>&1)
  rc=$?
  expect_code 3 "$rc" 'undeclared existing home'
  assert_contains "$out" 'MIGRATION' 'existing home did not receive a migration diagnostic'
  # A legacy home with the runtime installed and the project mapped is not
  # memory-inert, and this host has no node: ordinary workers still launch.
  write_ready_config "$w" 'http://127.0.0.1:1'
  nonode="$w/no-node-bin"
  mkdir -p "$nonode"
  for tool in bash env dirname basename awk sed grep cat rm mkdir chmod mv cut tr perl git; do
    ln -s "$(command -v "$tool")" "$nonode/$tool"
  done
  for h in codex pi; do
    : >"$w/context"
    : >"$w/proof"
    out=$(PATH="$nonode" memory "$w" worker-gate repo "$w/wt" "$h" "$w/repo/readme" "$w/context" "$w/proof" 2>&1) ||
      fail "legacy home refused an ordinary $h worker: $out"
    assert_contains "$out" 'HINDSIGHT_MEMORY: MIGRATION: project:repo has no config/hindsight-memory declaration' \
      "legacy $h worker launch had no migration diagnostic"
    assert_absent "$w/context" "legacy $h worker received Firstmate-provided recall"
    assert_absent "$w/proof" "legacy $h worker received a memory proof"
  done
  rm -f "$w/u/.hindsight/coding-agent.json"
  printf 'home posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  out=$(memory "$w" worker-gate repo "$w/wt" codex "$w/repo/readme" "$w/context" "$w/proof" 2>&1) &&
    fail 'an existing shared declaration silently accepted an unknown project worktree'
  assert_contains "$out" 'project:repo has no config/hindsight-memory declaration' 'unknown-worktree refusal did not name the missing owner record'
  printf 'project:repo posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' >"$w/h/config/hindsight-memory"
  rm -rf "$w/u/.hindsight/coding-agents" "$w/u/.claude" "$w/u/.codex"
  PATH="$nonode" memory "$w" worker-gate repo "$w/wt" pi "$w/repo/readme" "$w/context" "$w/proof" >/dev/null \
    || fail 'explicit disabled posture did not permit a non-memory harness on a host without node'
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
  grep -v retain_disabled "$w/events.jsonl" >"$w/events-no-stop.jsonl"
  out=$(memory "$w" worker-verify repo claude "$w/events-no-stop.jsonl" 2>&1) && fail 'strict recall-only passed without retain_disabled Stop evidence'
  assert_contains "$out" 'no retain_disabled Stop evidence recorded yet' 'missing retain_disabled evidence was not named'
  printf '%s\n' '{"ts":"2026-12-03T00:00:04Z","event":"retain_failed","bank":"bank-good"}' >>"$w/events.jsonl"
  out=$(memory "$w" worker-verify repo claude "$w/events.jsonl" 2>&1) && fail 'failed retain attempt passed recall-only verification'
  assert_contains "$out" 'failed memory lifecycle event' 'failed write attempt was not surfaced'
  pass 'undeclared homes migrate without writes, disabled is explicit, and compaction evidence is attributable'
}

test_inherited_change_is_regated() {
  local w child out rc
  w="$TMP_ROOT/inherited"
  child="$w/mate"
  mkdir -p "$w/home/config/secondmate-accounts/mate" "$w/home/data" "$w/home/state" \
    "$child/bin" "$child/config" "$child/data" "$child/state" "$child/projects" "$w/u/.claude"
  printf '# Firstmate fixture\n' >"$child/AGENTS.md"
  printf 'mate\n' >"$child/.fm-secondmate-home"
  printf 'secondmate:mate posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=local\n' \
    >"$w/home/config/hindsight-memory"
  {
    printf 'window=fm-mate\n'
    printf 'kind=secondmate\n'
    printf 'harness=claude\n'
    printf 'home=%s\n' "$child"
  } >"$w/home/state/mate.meta"
  printf -- '- mate - fixture (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$child" \
    >"$w/home/data/secondmates.md"
  # The launch pins this mate to an alternate Claude account through the
  # primary's config; only that account registers the memory hooks, and the
  # runtime maps the child home to a bank, so the mate is not memory-inert.
  install_runtime "$w/u" "$w/account"
  rm -f "$w/u/.codex/hooks.json"
  printf '%s\n' "$w/account" >"$w/home/config/secondmate-accounts/mate/claude-account"
  write_ready_config "$w" 'http://127.0.0.1:1' '' "$w/u" "$child"
  out=$(HOME="$w/u" CLAUDE_CONFIG_DIR='' CODEX_HOME='' FM_HOME="$w/home" FM_ROOT_OVERRIDE="$ROOT" FM_INHERITABLE_CONFIG=hindsight-memory \
    "$ROOT/bin/fm-config-push.sh" 2>&1)
  rc=$?
  expect_code 1 "$rc" 'inherited declaration gate on the selected account'
  assert_contains "$out" 'hindsight-memory: check failed after inheritance' 'regate failure was not surfaced'
  assert_contains "$out" "$w/account/settings.json" 'regate did not inspect the account the mate launches with'
  assert_grep 'secondmate:mate posture=disabled' "$child/config/hindsight-memory" 'declaration was not inherited byte-for-byte'
  printf '{}\n' >"$w/account/settings.json"
  printf 'secondmate:mate posture=disabled bank=none harnesses=none cadence=none retain=none seed=off placement=local\n\n' \
    >"$w/home/config/hindsight-memory"
  out=$(HOME="$w/u" CLAUDE_CONFIG_DIR='' CODEX_HOME='' FM_HOME="$w/home" FM_ROOT_OVERRIDE="$ROOT" FM_INHERITABLE_CONFIG=hindsight-memory \
    "$ROOT/bin/fm-config-push.sh" 2>&1) || fail "inherited declaration with an inert selected account failed: $out"
  assert_contains "$out" 'hindsight-memory: checked' 'passing regate was not reported'
  assert_grep 'subject=secondmate:mate posture=disabled' "$child/state/hindsight-memory/declaration" \
    'passing regate did not record the declaration the mate will launch under'
  pass 'an inherited memory declaration change is re-gated on the account the mate launches with'
}

# Execute what a spawned worker actually receives: the staged launch command
# with the harness replaced by an environment probe, and the launch brief's
# Codex recovery command run as written.
spawn_case() { # <name> <harness> <id>
  local c="$TMP_ROOT/$1"
  mkdir -p "$c"
  SPAWN_HOME="$c/home"
  SPAWN_PROJ="$c/project"
  SPAWN_WT="$c/wt"
  SPAWN_FAKEBIN=$(fm_test_make_spawn_fakebin "$c/fake" claude codex)
  fm_test_spawn_home "$SPAWN_HOME" "$2"
  fm_git_worktree "$SPAWN_PROJ" "$SPAWN_WT" "wt-$1"
  fm_test_spawn_brief "$SPAWN_HOME" "$3" "Keep the widget cache coherent for $3."
  install_runtime "$SPAWN_HOME/user-home"
  printf 'project:project posture=recall-only bank=bank-good harnesses=claude,codex cadence=session retain=none seed=off\n' \
    >"$SPAWN_HOME/config/hindsight-memory"
  SPAWN_LAUNCH_LOG="$c/launch.log"
  SPAWN_PANE_LOG="$c/pane.log"
  : >"$SPAWN_LAUNCH_LOG"
  : >"$SPAWN_PANE_LOG"
}

run_spawn_case() { # <id>
  FM_FAKE_LAUNCH_LOG="$SPAWN_LAUNCH_LOG" FM_FAKE_PANE_LOG="$SPAWN_PANE_LOG" \
    fm_test_run_spawn "$SPAWN_HOME" "$SPAWN_WT" "$SPAWN_FAKEBIN" "$1" "$SPAWN_PROJ" --mode no-mistakes --yolo off
}

test_claude_worker_receives_scoped_diagnostics() {
  local id=mem-claude-a1 out seen want
  spawn_case spawn-claude claude "$id"
  write_ready_config "$TMP_ROOT/spawn-claude" 'http://127.0.0.1:1' '' "$SPAWN_HOME/user-home" "$SPAWN_PROJ"
  printf '{"mcpServers":{"hindsight-notes":{"command":"hindsight-mcp"}}}\n' >"$SPAWN_HOME/user-home/.claude.json"
  printf 'project:project posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' \
    >"$SPAWN_HOME/config/hindsight-memory"
  rm -rf "$SPAWN_HOME/user-home/.hindsight/coding-agents"
  out=$(run_spawn_case "$id") || fail "disabled Claude worker with a user-scope MCP server did not launch: $out"
  node -e '
const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
if (!s.permissions.deny.includes("mcp__hindsight-notes")) throw new Error("deny lost");
if (!s.hooks || !s.hooks.UserPromptSubmit) throw new Error("busy hooks missing");
' "$SPAWN_WT/.claude/settings.local.json" || fail 'worker settings lost the MCP deny or the busy hooks'

  spawn_case spawn-claude-active claude "$id"
  write_ready_config "$TMP_ROOT/spawn-claude-active" 'http://127.0.0.1:1' '' "$SPAWN_HOME/user-home" "$SPAWN_PROJ"
  # The gate passes only through the home's bound profile; the default is gone.
  mv "$SPAWN_HOME/user-home/.hindsight/coding-agent.json" "$TMP_ROOT/spawn-claude-active/profile.json"
  printf '%s\n' "$TMP_ROOT/spawn-claude-active/profile.json" >"$SPAWN_HOME/config/hindsight-profile"
  out=$(run_spawn_case "$id") || fail "recall-only Claude worker did not launch: $out"
  assert_not_contains "$(cat "$SPAWN_LAUNCH_LOG" "$SPAWN_PANE_LOG")" "$TOKEN" 'the launch exposed a Hindsight credential'
  cat >"$SPAWN_FAKEBIN/claude" <<'FAKE'
#!/bin/sh
printf '%s\n' "${HINDSIGHT_DIAG_FILE-unset}"
printf '%s\n' "${HINDSIGHT_CONFIG-unset}" >&2
FAKE
  chmod +x "$SPAWN_FAKEBIN/claude"
  seen=$(env -i HOME="$TMP_ROOT/pane-home" PATH="$SPAWN_FAKEBIN:$PATH" TERM=xterm TMUX=synthetic-pane \
    /bin/sh -c "$(grep '^export ' "$SPAWN_PANE_LOG")
$(cat "$SPAWN_LAUNCH_LOG")" 2>"$TMP_ROOT/spawn-claude-active/profile.seen") || fail 'the emitted Claude launch failed to run'
  want="$(cd "$SPAWN_HOME/state" && pwd -P)/$id.hindsight-diag.jsonl"
  assert_equals "$want" "$seen" 'the Claude worker process did not inherit its task-scoped diagnostic file'
  assert_equals "$TMP_ROOT/spawn-claude-active/profile.json" "$(cat "$TMP_ROOT/spawn-claude-active/profile.seen")" \
    'the Claude worker process did not inherit the profile its gate verified'
  pass 'a Claude worker process inherits its task-scoped diagnostics and verified profile and keeps a per-worker MCP deny'
}

test_codex_worker_launch_disables_hindsight_mcp() {
  local id=mem-codex-mcp-a1 out args
  spawn_case spawn-codex-mcp codex "$id"
  printf 'project:project posture=disabled bank=none harnesses=none cadence=none retain=none seed=off\n' \
    >"$SPAWN_HOME/config/hindsight-memory"
  rm -rf "$SPAWN_HOME/user-home/.hindsight/coding-agents"
  printf '[mcp_servers.hindsight]\ncommand = "hindsight-mcp"\n\n[mcp_servers.docs]\ncommand = "docs-mcp"\n' \
    >"$SPAWN_HOME/user-home/.codex/config.toml"
  out=$(run_spawn_case "$id") || fail "disabled Codex worker with a user-scope Hindsight server did not launch: $out"
  cat >"$SPAWN_FAKEBIN/codex" <<'FAKE'
#!/bin/sh
for a in "$@"; do printf '%s\n' "$a"; done
FAKE
  chmod +x "$SPAWN_FAKEBIN/codex"
  args=$(env -i HOME="$TMP_ROOT/pane-home" PATH="$SPAWN_FAKEBIN:$PATH" TERM=xterm TMUX=synthetic-pane \
    /bin/sh -c "$(grep '^export ' "$SPAWN_PANE_LOG")
$(cat "$SPAWN_LAUNCH_LOG")") || fail 'the emitted Codex launch failed to run'
  printf '%s\n' "$args" | grep -qx 'mcp_servers.hindsight.enabled=false' ||
    fail 'the Codex worker process was not started with its Hindsight server disabled'
  assert_not_contains "$args" 'mcp_servers.docs' 'an unrelated Codex server was disabled'
  assert_equals "$(printf '[mcp_servers.hindsight]\ncommand = "hindsight-mcp"\n\n[mcp_servers.docs]\ncommand = "docs-mcp"')" \
    "$(cat "$SPAWN_HOME/user-home/.codex/config.toml")" 'the user Codex config was modified'
  pass 'a disabled Codex worker launches with only its Hindsight MCP server turned off'
}

test_codex_worker_recall_and_recovery() {
  local id=mem-codex-a1 port out recovery source
  spawn_case spawn-codex codex "$id"
  start_recall_server "$TMP_ROOT/spawn-codex" || fail 'recall server did not start'
  port=$(cat "$TMP_ROOT/spawn-codex/port")
  write_ready_config "$TMP_ROOT/spawn-codex" "http://127.0.0.1:$port" '' "$SPAWN_HOME/user-home" "$SPAWN_PROJ"
  out=$(run_spawn_case "$id") || fail "recall-only Codex worker did not launch: $out"
  source=$(cat "$SPAWN_HOME/data/$id/brief.md")
  assert_equals "$(printf '%s' "$source" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')" \
    "$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$TMP_ROOT/spawn-codex/query")" \
    'parent recall was not queried with the task brief alone'
  assert_grep 'historical fixture fact' "$SPAWN_HOME/data/$id/launch-brief.md" 'launch brief lacks the parent recall'
  recovery=$(awk '/recover this read-only recall/ { want = 1; next } want && /^    / { sub(/^    /, ""); print; exit }' \
    "$SPAWN_HOME/data/$id/launch-brief.md")
  [ -n "$recovery" ] || fail 'launch brief gives the Codex worker no compaction recovery command'
  : >"$TMP_ROOT/spawn-codex/requests"
  out=$(env -i HOME="$SPAWN_HOME/user-home" PATH="$PATH" /bin/sh -c "$recovery" 2>&1) ||
    fail "the Codex compaction recovery command failed: $out"
  assert_contains "$out" 'historical fixture fact' 'recovery did not return the declared bank recall'
  assert_grep 'POST /v1/default/banks/bank-good/memories/recall auth-ok' "$TMP_ROOT/spawn-codex/requests" \
    'recovery did not use the read-only recall endpoint of the declared bank'
  assert_grep 'mechanism=parent-recall' "$SPAWN_HOME/state/$id.hindsight-proof" 'recovery left no parent recall proof'
  kill "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=
  pass 'a Codex worker recall is task-specific and its compaction recovery re-recalls the declared bank'
}

fm_test_run \
  test_schema_and_explicit_intake \
  test_exact_worktree_and_strict_recall_only \
  test_same_uid_homes_bind_distinct_profiles \
  test_mcp_retain_exposure \
  test_worker_gate_checks_only_launching_harness \
  test_codex_worker_mcp_override_scope \
  test_disabled_claude_worker_denies_user_mcp \
  test_tracked_worker_settings_are_not_rewritten \
  test_codex_parent_recall_is_read_only \
  test_migration_disabled_and_compaction_evidence \
  test_inherited_change_is_regated \
  test_claude_worker_receives_scoped_diagnostics \
  test_codex_worker_launch_disables_hindsight_mcp \
  test_codex_worker_recall_and_recovery
