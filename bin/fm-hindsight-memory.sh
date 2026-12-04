#!/usr/bin/env bash
# fm-hindsight-memory.sh - one declared Hindsight memory provisioning path for
# a Firstmate home, its registered projects, persistent secondmates, and the
# Claude or Codex agents launched for those subjects.
#
# Usage:
#   fm-hindsight-memory.sh validate
#   fm-hindsight-memory.sh profile [<home>]
#   fm-hindsight-memory.sh status
#   fm-hindsight-memory.sh show <home|project:id|secondmate:id>
#   fm-hindsight-memory.sh home-check [--offline]
#   fm-hindsight-memory.sh home-gate <harness> [<home>]
#   fm-hindsight-memory.sh project-seed-check <project>
#   fm-hindsight-memory.sh project-check <project> <path> <harness> [--offline]
#   fm-hindsight-memory.sh worker-gate <project> <worktree> <harness> <brief> <context-file> <proof-file>
#   fm-hindsight-memory.sh codex-mcp-off <project> <worktree>
#   fm-hindsight-memory.sh worker-verify <project> <harness> <evidence-file> [--since <epoch>]
#   fm-hindsight-memory.sh secondmate-check <id> [--offline]
#   fm-hindsight-memory.sh secondmate-verify <id> [--since <epoch>]
#   fm-hindsight-memory.sh secondmate-gate <id> <harness> [<local-home>]
#   fm-hindsight-memory.sh secondmate-seed-check <id> <local|remote>
#   fm-hindsight-memory.sh host-probe <path> <subject> <posture> <bank|none> <harnesses|none> <harness> <cadence> <retain> <seed> [--offline] [--mark] [--home-account]
#   fm-hindsight-memory.sh host-events <path> <posture> <bank|none> [--since <epoch>]
#
# config/hindsight-memory is private, inherited local material. Each line is:
#
#   <subject> posture=<disabled|recall-only|recall-and-retain> bank=<id|none> harnesses=<claude|codex|claude,codex|none> cadence=<prompt|session|none> retain=<stop|none> seed=<on|off> [placement=<local|remote>]
#
# Subjects are `home`, `project:<registered-name>`, and
# `secondmate:<registered-id>`. placement is required only for a secondmate.
# An active home or secondmate uses cadence=prompt. An active project uses
# cadence=session; pane-backed Codex workers receive one deterministic
# parent-provided recall because Firstmate disables their unanswerable hook
# layer. disabled requires bank/harnesses/cadence/retain none and seed=off.
# recall-only requires retain=none and seed=off. recall-and-retain requires
# retain=stop and may set seed on or off. The host verifier enforces the exact
# bank, hook events, autoInject, prompt cadence, retainSessions, writeTools,
# seeding/import controls, MCP retain exposure, and API reachability without
# printing credentials. The declaration is checked again at every launch and
# recovery. docs/hindsight-memory.md owns operator setup and migration.
#
# A primary home resolves `home`. A seeded secondmate home resolves its own
# `secondmate:<id>` line from the inherited file using .fm-secondmate-home, so
# the primary can copy the file byte-for-byte to local and remote homes. The
# legacy config/secondmate-memory file remains supported only while this file is
# absent, through bin/fm-secondmate-memory.sh; both files together are refused.
#
# config/hindsight-profile is optional, host-local, and never inherited. Its one
# line is the absolute path of an existing native runtime profile (the file the
# runtime reads through HINDSIGHT_CONFIG). It lets homes that share one Unix
# account bind distinct profiles, and so distinct banks, without touching the
# default ~/.hindsight/coding-agent.json. Every subcommand binds HINDSIGHT_CONFIG
# from the subject home's file before it verifies anything; without the file the
# caller's HINDSIGHT_CONFIG, else the runtime default, applies. `profile` prints
# the bound path so fm-spawn and fm-primary-boot export the same profile into the
# launched harness. A malformed file or a missing profile refuses.
#
# Nothing here installs or updates Hindsight, edits its config, displays a
# credential, invents a bank, or calls a write endpoint. Parent recall calls
# only /memories/recall and records a credential-free proof. Exit 0 pass, 1
# refused, 2 usage, 3 undeclared, and 255 unknown remote completion.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
DECL="$CONFIG/hindsight-memory"
LEGACY_DECL="$CONFIG/secondmate-memory"
REG="$DATA/secondmates.md"
MARK_SUBDIR=state/hindsight-memory
DOC=docs/hindsight-memory.md
PROBE="$SCRIPT_DIR/fm-secondmate-memory-probe.mjs"

# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-worker-account-lib.sh
. "$SCRIPT_DIR/fm-worker-account-lib.sh"
# shellcheck source=bin/backends/t3code.sh
. "$SCRIPT_DIR/backends/t3code.sh"

usage() {
  sed -n '6,21p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

AMBIENT_HINDSIGHT_CONFIG=${HINDSIGHT_CONFIG-}
AMBIENT_HINDSIGHT_CONFIG_SET=${HINDSIGHT_CONFIG+1}

# bind_profile <config-dir>: export HINDSIGHT_CONFIG for the home owning
# <config-dir>, restoring the caller's binding when it declares no profile.
bind_profile() {
  local file="$1/hindsight-profile" lines path
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    if [ -n "$AMBIENT_HINDSIGHT_CONFIG_SET" ]; then
      export HINDSIGHT_CONFIG="$AMBIENT_HINDSIGHT_CONFIG"
    else
      unset HINDSIGHT_CONFIG
    fi
    return 0
  fi
  if [ -L "$file" ] || [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "error: config/hindsight-profile must be a readable regular file: $file" >&2
    return 1
  fi
  lines=$(LC_ALL=C awk 'NF { n++ } END { print n + 0 }' "$file")
  IFS= read -r path <"$file" || [ -n "$path" ]
  if [ "$lines" != 1 ] || [ -z "$path" ] || LC_ALL=C printf '%s' "$path" | LC_ALL=C grep -q '[[:cntrl:]]'; then
    echo "error: config/hindsight-profile must hold exactly one absolute profile path: $file" >&2
    return 1
  fi
  case "$path" in /*) ;; *) echo "error: config/hindsight-profile must hold an absolute path: $file" >&2; return 1 ;; esac
  if [ ! -f "$path" ] || [ ! -r "$path" ]; then
    echo "error: the Hindsight profile named by $file is not a readable file on this host" >&2
    return 1
  fi
  export HINDSIGHT_CONFIG="$path"
}

cmd_profile() {
  local config=$CONFIG
  [ -z "${1:-}" ] || config="$1/config"
  bind_profile "$config" || return 1
  printf '%s\n' "${HINDSIGHT_CONFIG:-$HOME/.hindsight/coding-agent.json}"
}

decl_records() {
  if { [ -e "$DECL" ] || [ -L "$DECL" ]; } && { [ -e "$LEGACY_DECL" ] || [ -L "$LEGACY_DECL" ]; }; then
    echo "error: config/hindsight-memory and legacy config/secondmate-memory are both present; migrate the secondmate lines, then remove the legacy file" >&2
    return 1
  fi
  [ -e "$DECL" ] || [ -L "$DECL" ] || return 0
  if [ -L "$DECL" ] || [ ! -f "$DECL" ] || [ ! -r "$DECL" ]; then
    echo "error: config/hindsight-memory must be a readable regular file: $DECL" >&2
    return 1
  fi
  LC_ALL=C awk '
    function err(m) { printf "error: config/hindsight-memory line %d: %s\n", NR, m > "/dev/stderr"; bad = 1 }
    /[\001-\010\013-\037\177]/ { err("contains a control character"); next }
    /^[ \t]*(#.*)?$/ { next }
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      sub(/[ \t]+$/, "", line)
      n = split(line, f, /[ \t]+/)
      subject = f[1]
      if (subject != "home" && subject !~ /^(project|secondmate):[A-Za-z0-9][A-Za-z0-9._-]*$/) { err("invalid subject \"" subject "\""); next }
      if (subject in seen) { err(subject " is declared twice"); next }
      seen[subject] = 1
      split("", kv)
      ok = 1
      for (i = 2; i <= n; i++) {
        eq = index(f[i], "=")
        if (eq < 2) { err("expected key=value, got \"" f[i] "\""); ok = 0; continue }
        k = substr(f[i], 1, eq - 1); v = substr(f[i], eq + 1)
        if (k != "posture" && k != "bank" && k != "harnesses" && k != "cadence" && k != "retain" && k != "seed" && k != "placement") { err("unknown key \"" k "\""); ok = 0; continue }
        if (k in kv) { err("key " k " appears twice"); ok = 0; continue }
        kv[k] = v
      }
      if (!ok) next
      split("posture bank harnesses cadence retain seed", req, " ")
      for (r = 1; r <= 6; r++) if (!(req[r] in kv)) { err(subject ": missing " req[r] "="); ok = 0 }
      if (!ok) next
      p = kv["posture"]; b = kv["bank"]; h = kv["harnesses"]
      c = kv["cadence"]; rt = kv["retain"]; sd = kv["seed"]
      hasPlacement = ("placement" in kv); pl = hasPlacement ? kv["placement"] : ""
      if (p != "disabled" && p != "recall-only" && p != "recall-and-retain") { err(subject ": posture must be disabled, recall-only, or recall-and-retain"); next }
      if (subject ~ /^secondmate:/) {
        if (pl != "local" && pl != "remote") { err(subject ": placement must be local or remote"); next }
      } else if (hasPlacement) { err(subject ": placement is only valid for a secondmate"); next }
      if (p == "disabled") {
        if (b != "none" || h != "none" || c != "none" || rt != "none" || sd != "off") { err(subject ": disabled needs bank=none harnesses=none cadence=none retain=none seed=off"); next }
      } else {
        if (b == "none" || b !~ /^[A-Za-z0-9][A-Za-z0-9._:-]*$/ || length(b) > 128) { err(subject ": bank must be one exact bank id (letters, digits, . _ : -)"); next }
        nh = split(h, hs, ","); hc = 0; hx = 0; hok = 1
        for (j = 1; j <= nh; j++) { if (hs[j] == "claude") hc++; else if (hs[j] == "codex") hx++; else hok = 0 }
        if (!hok || nh < 1 || hc > 1 || hx > 1) { err(subject ": harnesses must be claude, codex, or claude,codex"); next }
        h = (hc && hx) ? "claude,codex" : (hc ? "claude" : "codex")
        want = subject ~ /^project:/ ? "session" : "prompt"
        if (c != want) { err(subject ": active cadence must be " want); next }
        if (p == "recall-only" && (rt != "none" || sd != "off")) { err(subject ": recall-only needs retain=none seed=off"); next }
        if (p == "recall-and-retain" && rt != "stop") { err(subject ": recall-and-retain needs retain=stop"); next }
        if (p == "recall-and-retain" && sd != "on" && sd != "off") { err(subject ": seed must be on or off"); next }
      }
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", subject, p, b, h, c, rt, sd, pl
    }
    END { exit bad }
  ' "$DECL"
}

DECL_SUBJECT=
DECL_POSTURE=
DECL_BANK=
DECL_HARNESSES=
DECL_CADENCE=
DECL_RETAIN=
DECL_SEED=
DECL_PLACEMENT=
CODEX_MCP_OFF=
decl_lookup() {
  local subject=$1 records line
  records=$(decl_records) || return 1
  line=$(printf '%s\n' "$records" | awk -F '\t' -v subject="$subject" '$1 == subject { print; exit }')
  [ -n "$line" ] || return 3
  IFS=$'\t' read -r DECL_SUBJECT DECL_POSTURE DECL_BANK DECL_HARNESSES DECL_CADENCE DECL_RETAIN DECL_SEED DECL_PLACEMENT <<<"$line"
}

decl_text() {
  printf '%s posture=%s bank=%s harnesses=%s cadence=%s retain=%s seed=%s' \
    "$DECL_SUBJECT" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED"
  [ -z "$DECL_PLACEMENT" ] || printf ' placement=%s' "$DECL_PLACEMENT"
  printf '\n'
}

home_subject() {
  local marker="$FM_HOME/.fm-secondmate-home" id
  if [ -e "$marker" ] || [ -L "$marker" ]; then
    if [ -L "$marker" ] || [ ! -f "$marker" ] || [ ! -r "$marker" ]; then
      echo "error: secondmate identity marker must be a readable regular file: $marker" >&2
      return 1
    fi
    IFS= read -r id <"$marker" || id=
    case "$id" in
      '' | *[!A-Za-z0-9._-]*) echo "error: invalid secondmate identity marker at $marker" >&2; return 1 ;;
      *) printf 'secondmate:%s\n' "$id" ;;
    esac
  else
    printf 'home\n'
  fi
}

probe_fail() { printf 'fail %s: %s\nverdict fail\n' "$1" "$2"; }

mark_write() {
  local path=$1 dir="$1/$MARK_SUBDIR" tmp
  mkdir -p "$dir" && chmod 700 "$dir" || return 1
  tmp="$dir/.declaration.$$"
  printf 'subject=%s posture=%s bank=%s harnesses=%s cadence=%s retain=%s seed=%s\n' \
    "$DECL_SUBJECT" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" >"$tmp" &&
    chmod 600 "$tmp" && mv -f "$tmp" "$dir/declaration"
}

host_probe() {
  local path=$1 subject=$2 posture=$3 bank=$4 harnesses=$5 harness=$6 cadence=$7 retain=$8 seed=$9
  shift 9
  local offline=0 mark=0 home_account=0 account_config account root rc name
  local -a args
  DECL_SUBJECT=$subject
  DECL_POSTURE=$posture
  DECL_BANK=$bank
  DECL_HARNESSES=$harnesses
  DECL_CADENCE=$cadence
  DECL_RETAIN=$retain
  DECL_SEED=$seed
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --offline) offline=1 ;;
      --mark) mark=1 ;;
      --home-account) home_account=1 ;;
      *) usage ;;
    esac
    shift
  done
  case "$path" in /*) ;; *) probe_fail path "path must be absolute: $path"; return 1 ;; esac
  [ -d "$path" ] || { probe_fail path "declared path is absent on this host: $path"; return 1; }
  if [ "$posture" != disabled ]; then
    case ",$harnesses," in *",$harness,"*) ;; *) probe_fail harness "$subject runs $harness, but its memory declaration covers only $harnesses"; return 1 ;; esac
  else
    case "$harness" in
      claude | codex) harnesses=$harness ;;
      *)
        printf 'ok inert: %s loads no Hindsight runtime hook or MCP server\nverdict pass\n' "$harness"
        [ "$mark" -eq 1 ] || return 0
        mark_write "$path"
        return
        ;;
    esac
  fi
  account_config=$CONFIG
  [ "$home_account" -eq 0 ] || account_config="$path/config"
  if [ "$harness" = claude ] && [[ "$subject" == secondmate:* ]]; then
    account_config=$(fm_worker_account_config claude "$account_config" "${subject#secondmate:}") || { probe_fail account "Claude account pin for ${subject#secondmate:} cannot be inspected"; return 1; }
    account=$(fm_worker_account_resolve claude "$account_config" "Claude account pin" 2>&1) || { probe_fail account "$account"; return 1; }
    if [ -n "$account" ]; then
      root=$(printf '%s\n' "$account" | cut -f2)
      if [ -n "$root" ]; then export CLAUDE_CONFIG_DIR="$root"; else unset CLAUDE_CONFIG_DIR; fi
    fi
  fi
  command -v node >/dev/null 2>&1 || { probe_fail node "node is not on PATH"; return 1; }
  args=(config "$path" "$posture" "$bank" "$harnesses" --strict --cadence "$cadence" --retain "$retain" --seed "$seed")
  [ "$harness" != codex ] || [[ "$subject" != project:* ]] || args+=(--hook-mode parent)
  [ "$offline" -eq 0 ] || args+=(--offline)
  case ",$harnesses," in
    *,codex,*) ! fm_backend_t3code_codex_trusted "$path" "${subject%%:*}" || args+=(--codex-trusted) ;;
  esac
  if [ "$harness" = codex ]; then
    for name in $CODEX_MCP_OFF; do args+=(--codex-mcp-off "$name"); done
  fi
  node "$PROBE" "${args[@]}"
  rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  [ "$mark" -eq 1 ] || return 0
  mark_write "$path"
}

route_resolve() {
  local id=$1 remote
  ROUTE_REGISTERED=0; ROUTE_PLACEMENT=; ROUTE_HOME=
  [ -f "$REG" ] || return 0
  remote=$(secondmate_registry_field "$REG" "$id" remote 2>/dev/null) || return 0
  ROUTE_REGISTERED=1
  ROUTE_HOME=$(secondmate_registry_field "$REG" "$id" home)
  if [ "$remote" = 1 ]; then ROUTE_PLACEMENT=remote; else ROUTE_PLACEMENT=local; fi
}

declared_secondmate_route() {
  local id=$1 given=${2:-} rc
  decl_lookup "secondmate:$id"; rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  route_resolve "$id"
  [ "$ROUTE_REGISTERED" = 1 ] || { echo "error: secondmate $id is not registered in data/secondmates.md" >&2; return 1; }
  [ "$ROUTE_PLACEMENT" = "$DECL_PLACEMENT" ] || { echo "error: secondmate $id is declared placement=$DECL_PLACEMENT but routed as $ROUTE_PLACEMENT" >&2; return 1; }
  [ -z "$given" ] || ROUTE_HOME=$given
}

on_host() {
  local id=$1 sub=$2 rc out fn
  shift 2
  if [ "$DECL_PLACEMENT" = local ]; then
    fn=${sub//-/_}
    "$fn" "$@"
    return
  fi
  out=$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-on.sh" "$id" fm-hindsight-memory.sh "$sub" "$@" </dev/null 2>&1); rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  [ "$rc" -ne 255 ] || echo "error: secondmate $id host could not be reached; memory posture completion unknown" >&2
  return "$rc"
}

cmd_validate() {
  decl_records >/dev/null || return 1
  echo "ok: config/hindsight-memory"
}

cmd_status() {
  local records subject posture bank harnesses cadence retain seed placement
  records=$(decl_records) || return 1
  while IFS=$'\t' read -r subject posture bank harnesses cadence retain seed placement; do
    [ -n "$subject" ] || continue
    DECL_SUBJECT=$subject DECL_POSTURE=$posture DECL_BANK=$bank DECL_HARNESSES=$harnesses DECL_CADENCE=$cadence DECL_RETAIN=$retain DECL_SEED=$seed DECL_PLACEMENT=$placement decl_text
  done <<<"$records"
}

cmd_show() {
  local rc
  decl_lookup "$1"; rc=$?
  [ "$rc" -ne 0 ] || decl_text
  [ "$rc" -ne 3 ] || echo "$1 undeclared"
  return "$rc"
}

cmd_home_check() {
  local offline=${1:-} subject harness rc
  subject=$(home_subject) || return 1
  decl_lookup "$subject"; rc=$?
  [ "$rc" -ne 3 ] || { echo "$subject undeclared"; return 3; }
  [ "$rc" -eq 0 ] || return "$rc"
  harness=$("$SCRIPT_DIR/fm-harness.sh") || return 1
  if [ "$DECL_POSTURE" != disabled ]; then
    case "$harness" in claude|codex) ;; *) echo "error: $subject active memory verification supports Claude and Codex, not $harness" >&2; return 1 ;; esac
  fi
  host_probe "$FM_HOME" "$subject" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" ${offline:+--offline}
}

cmd_home_gate() {
  local harness=$1 path=${2:-$FM_HOME} subject rc
  subject=$(home_subject) || return 1
  decl_lookup "$subject"; rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "HINDSIGHT_MEMORY: MIGRATION: $subject has no config/hindsight-memory declaration; Firstmate grants it no write posture and cannot verify its current runtime ($DOC#migrate-existing-homes)" >&2
    return 3
  fi
  [ "$rc" -eq 0 ] || return 1
  host_probe "$path" "$subject" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" --offline --mark
}

cmd_project_seed_check() {
  local subject="project:$1" rc
  decl_lookup "$subject"; rc=$?
  [ "$rc" -ne 3 ] || { echo "error: declare $subject in config/hindsight-memory before project intake; disabled is an explicit posture ($DOC#declare-memory)" >&2; return 1; }
  [ "$rc" -eq 0 ]
}

cmd_project_check() {
  local project=$1 path=$2 harness=$3 offline=${4:-} rc
  decl_lookup "project:$project"; rc=$?
  [ "$rc" -ne 3 ] || { echo "project:$project undeclared"; return 3; }
  [ "$rc" -eq 0 ] || return "$rc"
  host_probe "$path" "project:$project" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" ${offline:+--offline}
}

publish_native_proof() {
  local harness=$1 proof=$2 dir tmp
  dir=${proof%/*}
  [ "$dir" != "$proof" ] || return 1
  mkdir -p "$dir" || return 1
  tmp="$proof.tmp.$$"
  umask 077
  printf 'mechanism=native-hooks\nbank=%s\nharness=%s\n' "$DECL_BANK" "$harness" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$proof"
}

# Names, for a declared project, each enabled Hindsight MCP server the selected
# Codex account would give <worktree>. A pane-backed Codex worker launches with
# `-c mcp_servers.<name>.enabled=false` for exactly these, and worker-gate
# verifies the same list through FM_HINDSIGHT_CODEX_MCP_OFF.
cmd_codex_mcp_off() {
  local project=$1 worktree=$2 trusted=
  decl_lookup "project:$project" 2>/dev/null || return 0
  command -v node >/dev/null 2>&1 || return 0
  ! fm_backend_t3code_codex_trusted "$worktree" project || trusted=--codex-trusted
  node "$PROBE" mcp-names "$worktree" codex $trusted 2>/dev/null | sed -n 's/^server //p' | tr '\n' ' ' | sed 's/ $//'
}

cmd_worker_gate() {
  local project=$1 worktree=$2 harness=$3 brief=$4 context=$5 proof=$6 rc out name verified
  CODEX_MCP_OFF=${FM_HINDSIGHT_CODEX_MCP_OFF:-}
  for name in $CODEX_MCP_OFF; do
    case "$name" in
      *[!A-Za-z0-9_-]*) echo "error: worker launch refused: Codex MCP override name $name is not a plain server name" >&2; return 1 ;;
    esac
  done
  if [ -n "$CODEX_MCP_OFF" ] && [ "$harness" != codex ]; then
    echo "error: worker launch refused: Codex MCP overrides apply only to a Codex worker" >&2
    return 1
  fi
  decl_lookup "project:$project"; rc=$?
  if [ "$rc" -eq 3 ]; then
    # A home that predates the shared declaration keeps its existing workflow
    # with a migration diagnostic and no Firstmate-provided recall or proof.
    # Once the shared file exists, every project is known to its owner and a
    # missing line is a hard refusal.
    if [ -e "$DECL" ] || [ -L "$DECL" ]; then
      echo "error: worker launch refused: project:$project has no config/hindsight-memory declaration; an unknown worktree may not create or write a bank ($DOC#declare-memory)" >&2
      return 1
    fi
    rm -f -- "$context" "$proof"
    echo "HINDSIGHT_MEMORY: MIGRATION: project:$project has no config/hindsight-memory declaration; the worker launches without Firstmate-provided memory until the home is migrated ($DOC#migrate-existing-homes)" >&2
    return 0
  fi
  [ "$rc" -eq 0 ] || return 1
  if [ "$DECL_POSTURE" != disabled ]; then
    case "$harness" in claude|codex) ;; *) echo "error: worker launch refused: active Hindsight provisioning supports Claude and Codex, not $harness" >&2; return 1 ;; esac
  fi
  if [ "$harness" = claude ] && command -v node >/dev/null 2>&1 &&
    ! git -C "$worktree" ls-files --error-unmatch .claude/settings.local.json >/dev/null 2>&1; then
    node "$PROBE" mcp-deny "$worktree" >&2 || return 1
  fi
  verified=$DECL_HARNESSES
  case ",$DECL_HARNESSES," in *",$harness,"*) verified=$harness ;; esac
  out=$(host_probe "$worktree" "project:$project" "$DECL_POSTURE" "$DECL_BANK" "$verified" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" --offline 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "error: worker launch refused: project:$project memory posture does not match $worktree" >&2
    printf '%s\n' "$out" | grep '^fail \|^error' >&2 || true
    return 1
  fi
  rm -f -- "$context" "$proof"
  [ "$DECL_POSTURE" != disabled ] || return 0
  if [ "$harness" = codex ]; then
    node "$PROBE" recall "$worktree" "$DECL_BANK" codex "$brief" "$context" "$proof" || return 1
  else
    : >"$context" || return 1
    chmod 600 "$context" || return 1
    publish_native_proof "$harness" "$proof" || return 1
  fi
}

cmd_worker_verify() {
  local project=$1 harness=$2 evidence=$3 rc
  shift 3
  decl_lookup "project:$project"; rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  if [ "$harness" = codex ]; then
    [ -f "$evidence" ] && [ ! -L "$evidence" ] || { printf 'fail evidence: parent recall proof is absent\nverdict fail\n'; return 1; }
    if ! grep -qx 'mechanism=parent-recall' "$evidence" ||
      ! grep -qx "bank=$DECL_BANK" "$evidence" ||
      ! grep -qx 'harness=codex' "$evidence"; then
      printf 'fail evidence: parent recall proof does not match project:%s\nverdict fail\n' "$project"
      return 1
    fi
    echo "ok evidence: read-only parent recall reached declared bank $DECL_BANK"
    echo "verdict pass"
  else
    node "$PROBE" events "$evidence" "$DECL_POSTURE" "$DECL_BANK" --strict "$@"
  fi
}

cmd_secondmate_check() {
  local id=$1 offline=${2:-} harness rc
  local -a extra=()
  declared_secondmate_route "$id"; rc=$?
  [ "$rc" -ne 3 ] || { echo "secondmate:$id undeclared"; return 3; }
  [ "$rc" -eq 0 ] || return "$rc"
  harness=$("$SCRIPT_DIR/fm-harness.sh" secondmate "$id") || return 1
  [ -z "$offline" ] || extra+=(--offline)
  [ "$DECL_PLACEMENT" != remote ] || extra+=(--home-account)
  [ "$DECL_PLACEMENT" != local ] || bind_profile "$ROUTE_HOME/config" || return 1
  on_host "$id" host-probe "$ROUTE_HOME" "secondmate:$id" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" ${extra[@]+"${extra[@]}"}
}

cmd_secondmate_verify() {
  local id=$1 rc
  shift
  declared_secondmate_route "$id"; rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  on_host "$id" host-events "$ROUTE_HOME" "$DECL_POSTURE" "$DECL_BANK" "$@"
}

cmd_secondmate_gate() {
  local id=$1 harness=$2 home=${3:-} rc out
  local -a extra=(--offline --mark)
  declared_secondmate_route "$id" "$home"; rc=$?
  if [ "$rc" -eq 3 ]; then echo "error: secondmate $id launch refused: no secondmate:$id declaration in config/hindsight-memory" >&2; return 1; fi
  [ "$rc" -eq 0 ] || return 1
  [ "$DECL_PLACEMENT" != remote ] || extra+=(--home-account)
  [ "$DECL_PLACEMENT" != local ] || bind_profile "$ROUTE_HOME/config" || return 1
  out=$(on_host "$id" host-probe "$ROUTE_HOME" "secondmate:$id" "$DECL_POSTURE" "$DECL_BANK" "$DECL_HARNESSES" "$harness" "$DECL_CADENCE" "$DECL_RETAIN" "$DECL_SEED" "${extra[@]}" 2>&1); rc=$?
  [ "$rc" -ne 0 ] || return 0
  echo "error: secondmate $id launch refused: its declared Hindsight posture is not what its host would run ($DOC#configure-a-host)" >&2
  printf '%s\n' "$out" | sed -n '1,20p' >&2
  [ "$rc" -ne 255 ] || return 255
  return 1
}

cmd_secondmate_seed_check() {
  local id=$1 placement=$2 rc
  case "$placement" in local|remote) ;; *) usage ;; esac
  decl_lookup "secondmate:$id"; rc=$?
  [ "$rc" -ne 3 ] || { echo "error: declare secondmate:$id in config/hindsight-memory before seeding it ($DOC#declare-memory)" >&2; return 1; }
  [ "$rc" -eq 0 ] || return 1
  [ "$DECL_PLACEMENT" = "$placement" ] || { echo "error: secondmate:$id is placement=$DECL_PLACEMENT but is being seeded $placement" >&2; return 1; }
}

cmd_host_events() {
  local path=$1 posture=$2 bank=$3
  shift 3
  [ -f "$path/$MARK_SUBDIR/declaration" ] || { probe_fail launch "subject has not launched under its declaration"; return 1; }
  node "$PROBE" events "$path/$MARK_SUBDIR/diag.jsonl" "$posture" "$bank" --strict "$@"
}

[ "$#" -ge 1 ] || usage
sub=$1; shift
[ "$sub" = profile ] || bind_profile "$CONFIG" || exit 1
case "$sub" in
  profile) [ "$#" -le 1 ] || usage; cmd_profile "$@" ;;
  validate) [ "$#" -eq 0 ] || usage; cmd_validate ;;
  status) [ "$#" -eq 0 ] || usage; cmd_status ;;
  show) [ "$#" -eq 1 ] || usage; cmd_show "$1" ;;
  home-check) case "$#:${1:-}" in 0:) cmd_home_check ;; 1:--offline) cmd_home_check --offline ;; *) usage ;; esac ;;
  home-gate) { [ "$#" -ge 1 ] && [ "$#" -le 2 ]; } || usage; cmd_home_gate "$@" ;;
  project-seed-check) [ "$#" -eq 1 ] || usage; cmd_project_seed_check "$1" ;;
  project-check) case "$#:${4:-}" in 3:) cmd_project_check "$@" ;; 4:--offline) cmd_project_check "$@" ;; *) usage ;; esac ;;
  codex-mcp-off) [ "$#" -eq 2 ] || usage; cmd_codex_mcp_off "$@" ;;
  worker-gate) [ "$#" -eq 6 ] || usage; cmd_worker_gate "$@" ;;
  worker-verify) [ "$#" -ge 3 ] || usage; cmd_worker_verify "$@" ;;
  secondmate-check) case "$#:${2:-}" in 1:) cmd_secondmate_check "$1" ;; 2:--offline) cmd_secondmate_check "$@" ;; *) usage ;; esac ;;
  secondmate-verify) case "$#:${2:-}" in 1:) cmd_secondmate_verify "$1" ;; 3:--since) cmd_secondmate_verify "$@" ;; *) usage ;; esac ;;
  secondmate-gate) { [ "$#" -ge 2 ] && [ "$#" -le 3 ]; } || usage; cmd_secondmate_gate "$@" ;;
  secondmate-seed-check) [ "$#" -eq 2 ] || usage; cmd_secondmate_seed_check "$@" ;;
  host-probe) [ "$#" -ge 9 ] || usage; host_probe "$@" ;;
  host-events) { [ "$#" -eq 3 ] || { [ "$#" -eq 5 ] && [ "$4" = --since ]; }; } || usage; cmd_host_events "$@" ;;
  *) usage ;;
esac
