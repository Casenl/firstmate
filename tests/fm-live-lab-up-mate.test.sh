#!/usr/bin/env bash
# Exercise up's mate readiness path with both supervision-host settings.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

command -v tmux >/dev/null 2>&1 || { echo 'ok - skipped: tmux is not installed'; exit 0; }
# shellcheck disable=SC2119 # No bases: the gate checks the real default ones.
fm_tmux_isolation_gate
TMP_ROOT=$(fm_test_tmproot fm-live-up-mate)
export HOME="$TMP_ROOT/user"
mkdir -p "$HOME/.pi/agent" "$HOME/.treehouse" "$TMP_ROOT/source/bin" "$TMP_ROOT/fakebin"
printf '{}\n' > "$HOME/.pi/agent/trust.json"
unset CLAUDE_CONFIG_DIR TMUX

# The operator account is Hindsight-enabled: the native runtime with Claude
# hooks, a runtime config that gives every directory memory, and a user-scope
# Hindsight MCP server holding a token.
TOKEN=fm-lab-secret-token-51c2
mkdir -p "$HOME/.hindsight/coding-agents/dist" "$HOME/.claude"
printf '{"name":"@vectorize-io/hindsight-coding-agents","version":"0.9.1"}\n' > "$HOME/.hindsight/coding-agents/package.json"
for f in claude-hook.js claude-sessionstart-hook.js claude-stop-hook.js; do printf '// stand-in\n' > "$HOME/.hindsight/coding-agents/dist/$f"; done
hook() { printf '[{"hooks":[{"type":"command","command":"node %s/.hindsight/coding-agents/dist/%s"}]}]' "$HOME" "$1"; }
printf '{"hooks":{"SessionStart":%s,"UserPromptSubmit":%s,"Stop":%s}}\n' \
  "$(hook claude-sessionstart-hook.js)" "$(hook claude-hook.js)" "$(hook claude-stop-hook.js)" > "$HOME/.claude/settings.json"
printf '{"serverMode":"self-hosted","apiUrl":"http://127.0.0.1:1","apiToken":"%s"}\n' "$TOKEN" > "$HOME/.hindsight/coding-agent.json"
printf '{"mcpServers":{"personal":{"type":"http","url":"https://hindsight.example.invalid/mcp","headers":{"Authorization":"Bearer %s"}}}}\n' "$TOKEN" > "$HOME/.claude.json"

# A source checkout with a stubbed mate launch: it creates the same observable
# mate window/lock and opt-out material, without contacting a model.
cp -R "$ROOT/bin/." "$TMP_ROOT/source/bin/"
cp "$ROOT/AGENTS.md" "$TMP_ROOT/source/AGENTS.md"
cat > "$TMP_ROOT/source/bin/fm-home-seed.sh" <<'SH'
#!/usr/bin/env bash
mkdir -p "$2/state" "$2/config" "$2/bin" "$FM_HOME/data"
cp "$FM_HOME/bin/fm-supervision-engine-lib.sh" "$2/bin/"
cp "$FM_HOME/config/hindsight-memory" "$2/config/hindsight-memory"
printf '%s\n' "$1" >"$2/.fm-secondmate-home"
printf -- '- %s - fixture (home: %s; scope: tests; projects: ; added 2026-12-03)\n' "$1" "$2" \
  >>"$FM_HOME/data/secondmates.md"
if [ -f "$FM_HOME/config/supervision-host-off" ]; then
  : > "$2/config/supervision-host-off"
fi
SH
cat > "$TMP_ROOT/source/bin/fm-spawn.sh" <<'SH'
#!/usr/bin/env bash
"$FM_HOME/bin/fm-secondmate-memory.sh" gate "$1" claude "$FM_HOME/../mate" >"$FM_HOME/../gate.out" 2>&1 || {
  cat "$FM_HOME/../gate.out" >&2
  exit 1
}
# The lab's explicit socket, never TMUX_TMPDIR alone, which falls back to the
# user's default server when its directory is missing.
lab_tmux() { tmux -S "${TMUX_TMPDIR:?}/tmux-$(id -u)/default" "$@"; }
lab_tmux new-window -d -t firstmate: -n "fm-$1" -c "$FM_HOME/../mate" 'exec sleep 45' || exit 1
pid=$(lab_tmux display-message -p -t "firstmate:=fm-$1" '#{pane_pid}')
printf '%s\n' "$pid" > "$FM_HOME/../mate/state/.lock"
printf 'window=firstmate:fm-%s\n' "$1" > "$FM_HOME/state/$1.meta"
SH
cat > "$TMP_ROOT/fakebin/claude" <<'SH'
#!/usr/bin/env bash
: > "$FM_HOME/state/.session-start-complete"
exec sleep 45
SH
chmod +x "$TMP_ROOT/source/bin/"{fm-home-seed,fm-spawn}.sh "$TMP_ROOT/fakebin/claude"
git -C "$TMP_ROOT/source" init -q -b main
git -C "$TMP_ROOT/source" add -A
git -C "$TMP_ROOT/source" -c user.name=t -c user.email=t@example.invalid commit -qm stub

cleanup_labs() {
  local root
  for root in "$TMP_ROOT"/lab-*; do
    [ -f "$root/.fm-live-lab" ] || continue
    PATH="$TMP_ROOT/fakebin:$PATH" "$ROOT/bin/fm-live-lab.sh" down "$root" >/dev/null 2>&1 || true
  done
  fm_test_cleanup
}
trap cleanup_labs EXIT

for mode in off on; do
  lab="$TMP_ROOT/lab-$mode"
  host=claude
  [ "$mode" = off ] && host=off
  out=$(PATH="$TMP_ROOT/fakebin:$PATH" SHELL=/bin/sh "$ROOT/bin/fm-live-lab.sh" up --harness claude --mate --supervision-host "$host" --source "$TMP_ROOT/source" --timeout 0 "$lab" 2>&1)
  rc=$?
  expect_code 1 "$rc" "unanswered probe leaves the $mode mate lab for inspection"
  assert_not_contains "$out" 'HOST_OFF: unbound variable' "up $mode sets mate readiness state"
  assert_contains "$out" 'ok mate:' "up $mode checks the launched mate"
  assert_contains "$out" 'primary: claude' "up $mode reaches primary launch"
  if [ "$mode" = off ]; then
    assert_present "$lab/mate/config/supervision-host-off" "off mate receives inherited opt-out"
  else
    assert_absent "$lab/mate/config/supervision-host-off" "on mate has no opt-out"
  fi
  # The real launch gate passed the declared disabled mate only because the
  # lab's runtime opt-out and the mate home's MCP deny are in place.
  mate_id=$(sed -n 's/^mate_id=//p' "$lab/.fm-live-lab")
  assert_grep "secondmate:$mate_id posture=disabled " "$lab/home/config/hindsight-memory" "lab mate is not declared disabled"
  gate() { env -u TMUX FM_HOME="$lab/home" "$lab/home/bin/fm-hindsight-memory.sh" secondmate-gate "$mate_id" claude "$lab/mate" 2>&1; }
  out=$(HINDSIGHT_CONFIG="$lab/hindsight/coding-agent.json" gate) || fail "gate refused the lab mate with the lab opt-out and deny: $out"
  out=$(gate) && fail "gate passed the lab mate under the operator's runtime config"
  assert_contains "$out" 'fail inert claude:' "operator runtime config not refused"
  mv "$lab/mate/.claude/settings.local.json" "$lab/mate-settings.json"
  out=$(HINDSIGHT_CONFIG="$lab/hindsight/coding-agent.json" gate) && fail "gate passed the lab mate without its MCP deny"
  assert_contains "$out" 'fail mcp claude: Hindsight MCP server personal' "operator MCP server not refused"
  assert_not_contains "$out" "$TOKEN" "gate printed the token"
  assert_not_contains "$out" 'example.invalid' "gate printed the server url"
  mv "$lab/mate-settings.json" "$lab/mate/.claude/settings.local.json"
  pass "up --mate with supervision host $mode reaches readiness"
done
