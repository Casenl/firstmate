#!/usr/bin/env bash
# fm-secondmate-memory.sh - compatibility entrypoint for the original
# secondmate-only Hindsight declaration. New declarations and every subject use
# bin/fm-hindsight-memory.sh; when config/hindsight-memory exists, the ordinary
# secondmate commands below delegate to that owner.
#
# Usage:
#   fm-secondmate-memory.sh validate
#   fm-secondmate-memory.sh status
#   fm-secondmate-memory.sh show <id>
#   fm-secondmate-memory.sh check <id> [--offline]
#   fm-secondmate-memory.sh verify <id> [--since <epoch-seconds>]
#   fm-secondmate-memory.sh gate <id> <harness> [<local-home>]
#   fm-secondmate-memory.sh seed-check <id> <local|remote>
#   fm-secondmate-memory.sh probe <home> <id> <posture> <bank|none> <harnesses|none> <harness> [--offline] [--mark] [--home-account]
#   fm-secondmate-memory.sh events <home> <posture> <bank|none> [--since <epoch-seconds>]
#
# The declaration lives in this home's private config/secondmate-memory, one
# line per secondmate; this compatibility header owns its schema and mechanics,
# while docs/hindsight-memory.md owns current operator setup, security
# boundaries, migration, and verification.
#
# validate     parses the whole declaration file and cross-checks each declared
#              placement against data/secondmates.md. A malformed file fails
#              every lookup below, so no secondmate launches on a guess.
# status       lists every registered secondmate with its declared posture, or
#              "undeclared" for a secondmate whose memory behavior this script
#              leaves exactly as it was, plus declarations naming no route.
# show         prints one normalized declaration; exit 3 when undeclared.
# check        runs the host-side probe for one declared secondmate on its own
#              host (locally, or through fm-on.sh for a remote route): the
#              native runtime, the declared harnesses' hooks in that harness's
#              user settings, the runtime's effective configuration for the
#              home (opt-in, exact bank, retainSessions, writeTools,
#              autoSeed and manageBankConfig for recall-only, token
#              presence), for recall-only and disabled that no Hindsight MCP
#              server or plugin the harness would load stays available, and,
#              unless --offline, a /v1/version reachability probe. It also
#              requires the secondmate's resolved harness to be one the
#              declaration covers. Exit 3 when undeclared.
# verify       reads the runtime's own diagnostic events recorded for this
#              secondmate since its launch under the declaration (the launch
#              points HINDSIGHT_DIAG_FILE at <home>/state/hindsight-memory/
#              diag.jsonl) and proves the posture: injection plus a successful
#              retain for recall-and-retain, injection with no retain for
#              recall-only, and no memory activity for disabled. Only counts
#              are printed. Exit 3 when undeclared.
# gate         is called by bin/fm-spawn.sh before every secondmate launch it
#              owns (never by the host-local leg of a remote launch, whose
#              parent already ran it). Undeclared: removes a stale launch
#              marker from a local home, prints one SECONDMATE_MEMORY:
#              migration warning, and succeeds so the launch proceeds
#              unchanged. Declared: refuses unless the
#              declared placement matches the route and an --offline check
#              passes, then writes the launch marker
#              <home>/state/hindsight-memory/declaration that makes fm-spawn
#              add HINDSIGHT_DIAG_FILE. Reachability is left to check: a server
#              outage degrades the runtime to memoryless turns and can neither
#              write nor widen memory, so it must not strand recovery.
# seed-check   is called by bin/fm-home-seed.sh and bin/fm-remote-home-seed.sh
#              before they change anything. A malformed file or a placement
#              mismatch refuses, and an undeclared id refuses, whether or not
#              the declaration file exists yet, unless data/secondmates.md
#              already registers it (a re-seed), which only prints the
#              SECONDMATE_MEMORY: migration warning.
# probe        is the host-side primitive behind check and gate; it resolves a
#              Claude secondmate's account pin (bin/fm-worker-account-lib.sh)
#              from this home's config, or with --home-account (a remote
#              route) from <home>'s own config, which is the one its
#              host-local launch reads, and whether that host's Codex user
#              config trusts <home> (bin/backends/t3code.sh), the only case in
#              which Codex applies <home>/.codex/config.toml, then runs
#              bin/fm-secondmate-memory-probe.mjs, which checks a disabled
#              secondmate's MCP servers for the harness it runs. --mark writes
#              the launch marker on success.
# events       is the host-side primitive behind verify.
#
# Nothing here installs packages, edits runtime or harness configuration,
# copies or prints a token, invents a bank id, or touches the Hindsight
# server beyond the read-only reachability probe. Exit 0 pass, 1 refused or
# failed, 2 usage, 3 undeclared, 255 SSH could not complete (remote
# completion unknown; the caller preserves the route).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
DECL="$CONFIG/secondmate-memory"
GENERIC_DECL="$CONFIG/hindsight-memory"
REG="$DATA/secondmates.md"
MARK_SUBDIR=state/hindsight-memory
DOC=docs/hindsight-memory.md

if [ -e "$GENERIC_DECL" ] || [ -L "$GENERIC_DECL" ]; then
  [ "$#" -ge 1 ] || { echo "usage: fm-secondmate-memory.sh <command>" >&2; exit 2; }
  generic_sub=$1
  shift
  case "$generic_sub" in
    validate|status) exec "$SCRIPT_DIR/fm-hindsight-memory.sh" "$generic_sub" "$@" ;;
    show) [ "$#" -eq 1 ] || { echo "usage: fm-secondmate-memory.sh show <id>" >&2; exit 2; }; exec "$SCRIPT_DIR/fm-hindsight-memory.sh" show "secondmate:$1" ;;
    check) exec "$SCRIPT_DIR/fm-hindsight-memory.sh" secondmate-check "$@" ;;
    verify) exec "$SCRIPT_DIR/fm-hindsight-memory.sh" secondmate-verify "$@" ;;
    gate) exec "$SCRIPT_DIR/fm-hindsight-memory.sh" secondmate-gate "$@" ;;
    seed-check) exec "$SCRIPT_DIR/fm-hindsight-memory.sh" secondmate-seed-check "$@" ;;
    *) ;;
  esac
  set -- "$generic_sub" "$@"
fi

# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-worker-account-lib.sh
. "$SCRIPT_DIR/fm-worker-account-lib.sh"
# shellcheck source=bin/backends/t3code.sh
. "$SCRIPT_DIR/backends/t3code.sh"

usage() {
  sed -n '6,15p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

# Prints one normalized "id<TAB>posture<TAB>bank<TAB>harnesses<TAB>placement"
# record per declaration. An absent file prints nothing and succeeds; any
# malformed line reports every error and fails.
decl_records() {
  [ -e "$DECL" ] || [ -L "$DECL" ] || return 0
  if [ -L "$DECL" ] || [ ! -f "$DECL" ] || [ ! -r "$DECL" ]; then
    echo "error: config/secondmate-memory must be a readable regular file: $DECL" >&2
    return 1
  fi
  LC_ALL=C awk '
    function err(m) { printf "error: config/secondmate-memory line %d: %s\n", NR, m > "/dev/stderr"; bad = 1 }
    /[\001-\010\013-\037\177]/ { err("contains a control character"); next }
    /^[ \t]*(#.*)?$/ { next }
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      sub(/[ \t]+$/, "", line)
      n = split(line, f, /[ \t]+/)
      id = f[1]
      if (id !~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/) { err("invalid secondmate id \"" id "\""); next }
      if (id in seen) { err("secondmate " id " is declared twice"); next }
      seen[id] = 1
      split("", kv)
      ok = 1
      for (i = 2; i <= n; i++) {
        eq = index(f[i], "=")
        if (eq < 2) { err("expected key=value, got \"" f[i] "\""); ok = 0; continue }
        k = substr(f[i], 1, eq - 1); v = substr(f[i], eq + 1)
        if (k != "posture" && k != "bank" && k != "harnesses" && k != "placement") { err("unknown key \"" k "\""); ok = 0; continue }
        if (k in kv) { err("key " k " appears twice"); ok = 0; continue }
        kv[k] = v
      }
      if (!ok) next
      split("posture bank harnesses placement", req, " ")
      for (r = 1; r <= 4; r++) if (!(req[r] in kv)) { err(id ": missing " req[r] "="); ok = 0 }
      if (!ok) next
      p = kv["posture"]; b = kv["bank"]; h = kv["harnesses"]; pl = kv["placement"]
      if (p != "disabled" && p != "recall-only" && p != "recall-and-retain") { err(id ": posture must be disabled, recall-only, or recall-and-retain"); next }
      if (pl != "local" && pl != "remote") { err(id ": placement must be local or remote"); next }
      if (p == "disabled") {
        if (b != "none") { err(id ": a disabled posture needs bank=none"); next }
        if (h != "none") { err(id ": a disabled posture needs harnesses=none"); next }
      } else {
        if (b == "none" || b !~ /^[A-Za-z0-9][A-Za-z0-9._:-]*$/ || length(b) > 128) { err(id ": bank must be one exact bank id (letters, digits, . _ : -)"); next }
        nh = split(h, hs, ",")
        c = 0; x = 0; hok = 1
        for (j = 1; j <= nh; j++) {
          if (hs[j] == "claude") c++
          else if (hs[j] == "codex") x++
          else hok = 0
        }
        if (!hok || nh < 1 || c > 1 || x > 1) { err(id ": harnesses must be claude, codex, or claude,codex"); next }
        h = (c && x) ? "claude,codex" : (c ? "claude" : "codex")
      }
      printf "%s\t%s\t%s\t%s\t%s\n", id, p, b, h, pl
    }
    END { exit bad }
  ' "$DECL"
}

# decl_lookup <id>: 0 declared (DECL_* set), 3 undeclared, 1 malformed file.
DECL_POSTURE=''
DECL_BANK=''
DECL_HARNESSES=''
DECL_PLACEMENT=''
decl_lookup() {
  local id=$1 records line
  records=$(decl_records) || return 1
  line=$(printf '%s\n' "$records" | awk -F '\t' -v id="$id" '$1 == id { print; exit }')
  [ -n "$line" ] || return 3
  IFS=$'\t' read -r _ DECL_POSTURE DECL_BANK DECL_HARNESSES DECL_PLACEMENT <<<"$line"
  return 0
}

decl_text() { # <id>
  printf '%s posture=%s bank=%s harnesses=%s placement=%s\n' "$1" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$DECL_PLACEMENT"
}

undeclared_notice() { # <id>
  echo "SECONDMATE_MEMORY: WARNING: secondmate $1 has no memory declaration in config/secondmate-memory; its Hindsight memory behavior is left unchanged and unchecked until you declare it ($DOC#migrate-existing-homes)" >&2
}

# route_resolve <id>: ROUTE_REGISTERED, ROUTE_PLACEMENT, ROUTE_HOME.
ROUTE_REGISTERED=0
ROUTE_PLACEMENT=''
ROUTE_HOME=''
route_resolve() {
  local id=$1 remote
  ROUTE_REGISTERED=0
  ROUTE_PLACEMENT=
  ROUTE_HOME=
  [ -f "$REG" ] || return 0
  remote=$(secondmate_registry_field "$REG" "$id" remote 2>/dev/null) || return 0
  ROUTE_REGISTERED=1
  ROUTE_HOME=$(secondmate_registry_field "$REG" "$id" home)
  if [ "$remote" = 1 ]; then ROUTE_PLACEMENT=remote; else ROUTE_PLACEMENT=local; fi
}

placement_matches() { # <id>
  [ "$ROUTE_REGISTERED" = 1 ] || return 0
  [ "$ROUTE_PLACEMENT" = "$DECL_PLACEMENT" ] && return 0
  echo "error: secondmate $1 is declared placement=$DECL_PLACEMENT but data/secondmates.md routes it as $ROUTE_PLACEMENT" >&2
  return 1
}

# Probe-format failure line, so every refusal reads the same way.
probe_fail() { # <check> <detail>
  printf 'fail %s: %s\nverdict fail\n' "$1" "$2"
}

cmd_validate() {
  local records rc=0 id posture bank harnesses placement
  records=$(decl_records) || return 1
  while IFS=$'\t' read -r id posture bank harnesses placement; do
    [ -n "$id" ] || continue
    route_resolve "$id"
    DECL_PLACEMENT=$placement
    placement_matches "$id" || rc=1
  done <<<"$records"
  [ "$rc" -eq 0 ] && echo "ok: config/secondmate-memory"
  return "$rc"
}

cmd_status() {
  local records line id registered=" "
  records=$(decl_records) || return 1
  if [ -f "$REG" ]; then
    while IFS= read -r line; do
      secondmate_registry_parse_line "$line" || continue
      [ -n "$SECONDMATE_REGISTRY_ID" ] || continue
      id=$SECONDMATE_REGISTRY_ID
      registered="$registered$id "
      route_resolve "$id"
      if decl_lookup "$id"; then
        if [ "$DECL_PLACEMENT" = "$ROUTE_PLACEMENT" ]; then
          decl_text "$id"
        else
          printf '%s placement mismatch: declared %s, routed %s\n' "$id" "$DECL_PLACEMENT" "$ROUTE_PLACEMENT"
        fi
      else
        printf '%s undeclared placement=%s (memory behavior unchanged; %s#migrate-an-existing-secondmate)\n' "$id" "$ROUTE_PLACEMENT" "$DOC"
      fi
    done <"$REG"
  fi
  while IFS=$'\t' read -r id _; do
    [ -n "$id" ] || continue
    case "$registered" in *" $id "*) ;; *) printf '%s declared but not registered in data/secondmates.md\n' "$id" ;; esac
  done <<<"$records"
}

cmd_show() {
  local id=$1 rc
  decl_lookup "$id"
  rc=$?
  case "$rc" in
    0) decl_text "$id" ;;
    3) echo "$id undeclared" ;;
  esac
  return "$rc"
}

mark_write() { # <home> <posture> <bank> <harnesses>
  local dir="$1/$MARK_SUBDIR" tmp
  mkdir -p "$dir" && chmod 700 "$dir" || return 1
  tmp="$dir/.declaration.$$"
  printf 'posture=%s bank=%s harnesses=%s\n' "$2" "$3" "$4" >"$tmp" && mv -f "$tmp" "$dir/declaration"
}

# Host-side primitive: resolve the Claude account root this launch reads,
# then evaluate. Prints probe lines; returns the probe's verdict.
cmd_probe() {
  local home=$1 id=$2 posture=$3 bank=$4 harnesses=$5 harness=$6
  shift 6
  local offline=0 mark=0 home_account=0 account_config account root rc
  local -a args
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --offline) offline=1 ;;
      --mark) mark=1 ;;
      --home-account) home_account=1 ;;
      *) usage ;;
    esac
    shift
  done
  case "$home" in /*) ;; *) probe_fail home "home must be an absolute path: $home"; return 1 ;; esac
  [ -d "$home" ] || { probe_fail home "secondmate home is absent on this host: $home"; return 1; }
  if [ "$posture" != disabled ]; then
    case ",$harnesses," in
      *",$harness,"*) ;;
      *) probe_fail harness "secondmate $id runs $harness, but its memory declaration covers only $harnesses"; return 1 ;;
    esac
  fi
  account_config=$CONFIG
  [ "$home_account" -eq 0 ] || account_config="$home/config"
  if [ "$harness" = claude ]; then
    account_config=$(fm_worker_account_config claude "$account_config" "$id") || { probe_fail account "Claude account pin for $id cannot be inspected"; return 1; }
    account=$(fm_worker_account_resolve claude "$account_config" "Claude account pin" 2>&1) || { probe_fail account "$account"; return 1; }
    if [ -n "$account" ]; then
      root=$(printf '%s\n' "$account" | cut -f2)
      if [ -n "$root" ]; then export CLAUDE_CONFIG_DIR="$root"; else unset CLAUDE_CONFIG_DIR; fi
    fi
  fi
  if ! command -v node >/dev/null 2>&1; then
    probe_fail node "node is not on PATH, so this host's memory posture cannot be inspected"
    return 1
  fi
  args=(config "$home" "$posture" "$bank" "$harnesses")
  [ "$posture" != disabled ] || args=(config "$home" "$posture" "$bank" "$harness")
  [ "$offline" -eq 0 ] || args+=(--offline)
  ! fm_backend_t3code_codex_trusted "$home" secondmate || args+=(--codex-trusted)
  node "$SCRIPT_DIR/fm-secondmate-memory-probe.mjs" "${args[@]}"
  rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  [ "$mark" -eq 1 ] || return 0
  mark_write "$home" "$posture" "$bank" "$harnesses" || {
    probe_fail marker "could not write $home/$MARK_SUBDIR/declaration"
    return 1
  }
}

cmd_events() {
  local home=$1 posture=$2 bank=$3
  shift 3
  if [ ! -f "$home/$MARK_SUBDIR/declaration" ]; then
    probe_fail launch "this secondmate has not been launched under its memory declaration yet; relaunch it"
    return 1
  fi
  if ! command -v node >/dev/null 2>&1; then
    probe_fail events "node is not on PATH"
    return 1
  fi
  node "$SCRIPT_DIR/fm-secondmate-memory-probe.mjs" events "$home/$MARK_SUBDIR/diag.jsonl" "$posture" "$bank" "$@"
}

# Runs one host-side subcommand where the secondmate lives. Remote SSH exit 255
# is returned unchanged and named, because completion is unknown.
on_host() { # <id> <subcommand> [args...]
  local id=$1 sub=$2 rc out
  shift 2
  if [ "$DECL_PLACEMENT" = local ]; then
    "cmd_$sub" "$@"
    return
  fi
  out=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-on.sh" "$id" fm-secondmate-memory.sh "$sub" "$@" </dev/null 2>&1)
  rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  if [ "$rc" -eq 255 ]; then
    echo "error: secondmate $id host could not be reached; memory posture completion unknown" >&2
  elif [ "$rc" -ne 0 ] && ! printf '%s\n' "$out" | grep -q '^verdict '; then
    echo "error: secondmate $id host could not run fm-secondmate-memory.sh; update that host's Firstmate code root" >&2
  fi
  return "$rc"
}

declared_route() { # <id> [local-home]: lookup, route, placement, home
  local id=$1 given=${2:-} rc
  decl_lookup "$id"
  rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  route_resolve "$id"
  placement_matches "$id" || return 1
  [ -z "$given" ] || ROUTE_HOME=$given
  if [ -z "$ROUTE_HOME" ]; then
    echo "error: secondmate $id is not registered in data/secondmates.md" >&2
    return 1
  fi
}

cmd_check() {
  local id=$1 offline=${2:-} harness rc
  local -a args
  declared_route "$id"
  rc=$?
  [ "$rc" -ne 3 ] || { echo "$id undeclared"; return 3; }
  [ "$rc" -eq 0 ] || return "$rc"
  harness=$("$SCRIPT_DIR/fm-harness.sh" secondmate "$id") || return 1
  args=("$ROUTE_HOME" "$id" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness")
  [ -z "$offline" ] || args+=(--offline)
  [ "$DECL_PLACEMENT" != remote ] || args+=(--home-account)
  on_host "$id" probe "${args[@]}"
}

cmd_verify() {
  local id=$1 rc
  shift
  declared_route "$id"
  rc=$?
  [ "$rc" -ne 3 ] || { echo "$id undeclared"; return 3; }
  [ "$rc" -eq 0 ] || return "$rc"
  on_host "$id" events "$ROUTE_HOME" "$DECL_POSTURE" "$DECL_BANK" "$@"
}

cmd_gate() {
  local id=$1 harness=$2 home=${3:-} rc out
  local -a args
  decl_lookup "$id"
  rc=$?
  if [ "$rc" -eq 3 ]; then
    [ -z "$home" ] || rm -f "$home/$MARK_SUBDIR/declaration"
    undeclared_notice "$id"
    return 0
  fi
  if [ "$rc" -ne 0 ]; then
    echo "error: secondmate $id launch refused: config/secondmate-memory is malformed" >&2
    return 1
  fi
  declared_route "$id" "$home" || {
    echo "error: secondmate $id launch refused: its memory declaration does not match its route" >&2
    return 1
  }
  args=("$ROUTE_HOME" "$id" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" --offline --mark)
  [ "$DECL_PLACEMENT" != remote ] || args+=(--home-account)
  out=$(on_host "$id" probe "${args[@]}" 2>&1)
  rc=$?
  [ "$rc" -ne 0 ] || return 0
  echo "error: secondmate $id launch refused: its declared memory posture ($DECL_POSTURE, bank $DECL_BANK) is not what its host would run ($DOC#configure-a-host)" >&2
  printf '%s\n' "$out" | grep '^fail \|^error' >&2 || true
  [ "$rc" -ne 255 ] || return 255
  return 1
}

cmd_seed_check() {
  local id=$1 placement=$2 rc
  case "$placement" in local | remote) ;; *) usage ;; esac
  decl_lookup "$id"
  rc=$?
  case "$rc" in
    0)
      [ "$DECL_PLACEMENT" = "$placement" ] && return 0
      echo "error: secondmate $id is declared placement=$DECL_PLACEMENT in config/secondmate-memory but is being seeded $placement" >&2
      return 1
      ;;
    3)
      route_resolve "$id"
      if [ "$ROUTE_REGISTERED" = 1 ]; then
        undeclared_notice "$id"
        return 0
      fi
      echo "error: declare secondmate $id's memory posture in config/secondmate-memory before seeding it (posture=disabled bank=none harnesses=none placement=$placement is an explicit choice; $DOC#declare-memory)" >&2
      return 1
      ;;
    *)
      echo "error: seed refused: config/secondmate-memory is malformed" >&2
      return 1
      ;;
  esac
}

[ "$#" -ge 1 ] || usage
sub=$1
shift
case "$sub" in
  validate) [ "$#" -eq 0 ] || usage; cmd_validate ;;
  status) [ "$#" -eq 0 ] || usage; cmd_status ;;
  show) [ "$#" -eq 1 ] || usage; cmd_show "$1" ;;
  check)
    case "$#:${2:-}" in
      1:) cmd_check "$1" ;;
      2:--offline) cmd_check "$1" --offline ;;
      *) usage ;;
    esac
    ;;
  verify)
    case "$#:${2:-}" in
      1:) cmd_verify "$1" ;;
      3:--since) cmd_verify "$1" --since "$3" ;;
      *) usage ;;
    esac
    ;;
  gate) { [ "$#" -ge 2 ] && [ "$#" -le 3 ]; } || usage; cmd_gate "$@" ;;
  seed-check) [ "$#" -eq 2 ] || usage; cmd_seed_check "$1" "$2" ;;
  probe) [ "$#" -ge 6 ] || usage; cmd_probe "$@" ;;
  events) { [ "$#" -eq 3 ] || { [ "$#" -eq 5 ] && [ "$4" = --since ]; }; } || usage; cmd_events "$@" ;;
  *) usage ;;
esac
