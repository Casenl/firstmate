#!/usr/bin/env bash
# Opt-in captain attention reminders through the watcher's real tick and a
# recording herdr stand-in. No endpoint, harness process, model call, or
# remote host is needed, and no reminder ever queues a wake.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-watch-captain-attention)
export FM_HOME="$TMP_ROOT" FM_STATE_OVERRIDE="$TMP_ROOT/state"
export FM_CONFIG_OVERRIDE="$TMP_ROOT/config"
mkdir -p "$FM_STATE_OVERRIDE" "$FM_CONFIG_OVERRIDE" "$TMP_ROOT/bin"
# shellcheck source=bin/fm-watch.sh
. "$ROOT/bin/fm-watch.sh"

export TZ=UTC
NOTIFY_LOG="$TMP_ROOT/notify.log"
HERDR_RESULT="$TMP_ROOT/herdr-result"
HERDR_SHOWN="$TMP_ROOT/herdr-shown"
# Replies in herdr 0.9.5's notification show shape; herdr-shown picks the
# shown value (default true) and herdr-result the exit status (default 0).
cat > "$TMP_ROOT/bin/herdr" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> '$NOTIFY_LOG'
shown=\$(cat '$HERDR_SHOWN' 2>/dev/null || echo true)
if [ "\$shown" = true ]; then reason=shown; else reason=disabled; fi
printf '{"id":"cli:notification:show","result":{"reason":"%s","shown":%s,"type":"notification_show"}}\n' "\$reason" "\$shown"
exit "\$(cat '$HERDR_RESULT' 2>/dev/null || echo 0)"
EOF
chmod +x "$TMP_ROOT/bin/herdr"
PATH="$TMP_ROOT/bin:$PATH"

# 2026-12-02 00:00 UTC; the reminders below are timed from 10:00 that day.
DAY=1796169600
T0=$((DAY + 36000))
LEDGER="$STATE/.captain-attention-reminders"

reset_case() {
  rm -f -- "$STATE"/* "$STATE"/.[!.]* "$CONFIG"/* "$NOTIFY_LOG" "$HERDR_RESULT" "$HERDR_SHOWN"
  rm -rf -- "$TMP_ROOT/data" "$TMP_ROOT/.tasks.toml"
  touch "$CONFIG/captain-attention-reminders"
}

notifications() {
  if [ -f "$NOTIFY_LOG" ]; then wc -l < "$NOTIFY_LOG" | tr -d ' '; else printf 0; fi
}

ledger_ids() {
  cut -f1 "$LEDGER" 2>/dev/null | sort | tr '\n' ' '
}

no_wakes() {
  [ ! -s "$FM_WAKE_QUEUE" ] || fail "a captain reminder queued a supervision wake"
}

test_disabled() {
  reset_case
  rm -f -- "$CONFIG/captain-attention-reminders"
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$((T0 - 9000))" > "$STATE/worker.status"
  captain_attention_reminder_tick "$T0"
  [ "$(notifications)" = 0 ] || fail "disabled flag sent a notification"
  [ ! -e "$LEDGER" ] || fail "disabled flag wrote a ledger"
  [ ! -e "$STATE/.worker.open-decisions-cursor.timed" ] || fail "disabled flag folded status"
  pass "absent flag notifies nothing and reads nothing"
}

test_classification() {
  reset_case
  local url=https://github.com/o/r/pull/7 merged=https://github.com/o/r/pull/8
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/decide.status"
  printf 'blocked: credential needed\n' > "$STATE/cred.status"
  printf 'needs-decision [at=%s] [key=x]: choose\npaused: waiting on vendor\n' "$T0" > "$STATE/waits.status"
  printf 'needs-decision [at=%s] [key=captain-hold-later-1] [until=2026-12-20]: held\n' "$T0" > "$STATE/mate.status"
  printf 'needs-decision [at=%s] [key=captain-hold-now-1]: held\n' "$T0" >> "$STATE/mate.status"
  printf 'kind=ship\nyolo=off\nmode=no-mistakes\npr=%s\n' "$url" > "$STATE/ship.meta"
  printf 'done: PR ready\n' > "$STATE/ship.status"
  printf 'kind=ship\nyolo=on\nmode=no-mistakes\npr=https://github.com/o/r/pull/9\n' > "$STATE/auto.meta"
  printf 'kind=secondmate\nyolo=off\npr=https://github.com/o/r/pull/10\n' > "$STATE/mate.meta"
  printf 'kind=ship\nyolo=off\nmode=no-mistakes\npr=%s\n' "$merged" > "$STATE/landed.meta"
  fm_pr_url_parse "$merged"
  fm_pr_poll_merge_mark_notified "$STATE" landed "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER"
  printf 'kind=ship\nyolo=off\nmode=local-only\n' > "$STATE/branch.meta"
  printf 'done: ready branch\n' > "$STATE/branch.status"
  printf 'kind=ship\nyolo=off\nmode=local-only\n' > "$STATE/busy.meta"
  printf 'working: still building\n' > "$STATE/busy.status"
  captain_attention_reminder_tick "$T0"
  local want="decision:cred:default:unknown decision:decide:api:$T0 decision:mate:captain-hold-now-1:$T0 review:branch:local review:ship:$url "
  [ "$(ledger_ids)" = "$want" ] || fail "unexpected attention items: $(ledger_ids)"
  [ "$(notifications)" = 0 ] || fail "a fresh item was reminded before one interval"
  no_wakes
  pass "decisions, blockers, relayed holds, PRs, and ready branches are classified; waits, deferrals, yolo, mates, and merged PRs are not"
}

test_pr_waits_for_done() {
  reset_case
  local url=https://github.com/o/r/pull/7
  printf 'kind=ship\nyolo=off\nmode=no-mistakes\npr=%s\n' "$url" > "$STATE/ship.meta"
  printf 'done: first pass\nworking: fixing CI\n' > "$STATE/ship.status"
  captain_attention_reminder_tick "$T0"
  [ "$(ledger_ids)" = '' ] || fail "a PR whose worker is still working was an item: $(ledger_ids)"
  printf 'done: CI green\n' >> "$STATE/ship.status"
  captain_attention_reminder_tick "$((T0 + 60))"
  [ "$(ledger_ids)" = "review:ship:$url " ] || fail "a PR whose worker is done was not an item: $(ledger_ids)"
  pass "a recorded PR counts only once the newest worker line is done"
}

test_backlog_hold_dedupes_its_task() {
  command -v tasks-axi >/dev/null 2>&1 || { pass "skipped: tasks-axi not found"; return; }
  reset_case
  mkdir -p "$TMP_ROOT/data"
  fm_test_tasks_toml "$TMP_ROOT/.tasks.toml"
  printf '# Backlog\n\n## Queued\n%s\n%s\n%s\n## In flight\n\n## Done\n- [x] answered - A (since 2026-11-01) (hold: x) (hold-kind: captain)\n' \
    '- [ ] decide - Decide (since 2026-11-01) (hold: pick) (hold-kind: captain)' \
    '- [ ] later - Later (since 2026-11-01) (hold: pick) (hold-kind: captain) (hold-until: 2026-12-03)' \
    '- [ ] wait - Wait (since 2026-11-01) (hold: vendor) (hold-kind: external)' > "$TMP_ROOT/data/backlog.md"
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/decide.status"
  captain_attention_reminder_tick "$T0"
  [ "$(ledger_ids)" = 'hold:decide ' ] || fail "backlog hold did not cover its task's decision: $(ledger_ids)"
  rm -f -- "$STATE/.captain-attention-holds"
  captain_attention_reminder_tick "$((DAY + 86400 + 36000))"
  [ "$(ledger_ids)" = 'hold:decide hold:later ' ] || fail "an arrived --until date did not join: $(ledger_ids)"
  pass "a backlog captain hold is one item for its task, and a deferred hold joins on its date"
}

test_repeat_timing() {
  reset_case
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/worker.status"
  captain_attention_reminder_tick "$((T0 + 7199))"
  [ "$(notifications)" = 0 ] || fail "reminded before the interval elapsed"
  captain_attention_reminder_tick "$((T0 + 7200))"
  [ "$(notifications)" = 1 ] || fail "not reminded once the interval elapsed"
  grep -F -- 'Firstmate: 1 item waits for you --body worker needs-decision --sound request' "$NOTIFY_LOG" >/dev/null \
    || fail "unexpected notification: $(cat "$NOTIFY_LOG")"
  captain_attention_reminder_tick "$((T0 + 7200))"
  captain_attention_reminder_tick "$((T0 + 14399))"
  [ "$(notifications)" = 1 ] || fail "repeated more often than the interval"
  captain_attention_reminder_tick "$((T0 + 14400))"
  [ "$(notifications)" = 2 ] || fail "did not repeat one interval after the reminder"
  no_wakes
  pass "an item is reminded after one interval and then exactly once per interval"
}

test_batching_and_concise_body() {
  reset_case
  local t
  for t in a b c d e; do
    printf 'blocked [at=%s] [key=k]: stuck\n' "$T0" > "$STATE/$t.status"
  done
  captain_attention_reminder_tick "$((T0 + 7200))"
  [ "$(notifications)" = 1 ] || fail "due items were not batched into one notification"
  grep -F -- 'Firstmate: 5 items wait for you --body a blocked; b blocked; c blocked; +2 more --sound request' "$NOTIFY_LOG" >/dev/null \
    || fail "unexpected batched notification: $(cat "$NOTIFY_LOG")"
  pass "due items share one concise notification"
}

test_restart_persistence() {
  reset_case
  printf 'blocked: credential needed\n' > "$STATE/worker.status"
  captain_attention_reminder_tick "$T0"
  # A watcher restart is a fresh process over the same home.
  bash -c '. "$1/bin/fm-watch.sh"; captain_attention_reminder_tick "$2"' _ "$ROOT" "$((T0 + 7199))"
  [ "$(notifications)" = 0 ] || fail "a restart reset the first-seen time"
  bash -c '. "$1/bin/fm-watch.sh"; captain_attention_reminder_tick "$2"' _ "$ROOT" "$((T0 + 7200))"
  [ "$(notifications)" = 1 ] || fail "restarted watcher missed the due reminder"
  bash -c '. "$1/bin/fm-watch.sh"; captain_attention_reminder_tick "$2"' _ "$ROOT" "$((T0 + 7300))"
  [ "$(notifications)" = 1 ] || fail "a restart repeated the reminder inside the interval"
  pass "first-seen and last-reminded times survive watcher restarts"
}

test_window_boundaries() {
  local d=$DAY
  captain_attention_window_open "$((d + 5 * 3600 + 59 * 60))" && fail "05:59 counted inside"
  captain_attention_window_open "$((d + 6 * 3600))" || fail "06:00 counted outside"
  captain_attention_window_open "$((d + 21 * 3600 + 59 * 60))" || fail "21:59 counted outside"
  captain_attention_window_open "$((d + 22 * 3600))" && fail "22:00 counted inside"
  TZ=UTC-2 captain_attention_window_open "$((d + 4 * 3600))" || fail "local time was not used"
  TZ=UTC-2 captain_attention_window_open "$((d + 20 * 3600))" && fail "local 22:00 counted inside"
  pass "the 06:00-22:00 local-time window is start-inclusive and end-exclusive"
}

test_window_holds_back_until_open() {
  reset_case
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$((DAY - 86400))" > "$STATE/worker.status"
  captain_attention_reminder_tick "$((DAY + 5 * 3600 + 59 * 60))"
  [ "$(notifications)" = 0 ] || fail "reminded before the window opened"
  captain_attention_reminder_tick "$((DAY + 6 * 3600))"
  [ "$(notifications)" = 1 ] || fail "did not remind when the window opened"
  printf 'needs-decision [at=%s] [key=late]: choose\n' "$((DAY + 6 * 3600))" > "$STATE/late.status"
  captain_attention_reminder_tick "$((DAY + 22 * 3600))"
  [ "$(notifications)" = 1 ] || fail "reminded at 22:00"
  pass "outside the window nothing is sent and the first open minute catches up"
}

test_presence() {
  reset_case
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/worker.status"
  printf 'mode: away\n' > "$STATE/.afk-contract"
  captain_attention_reminder_tick "$((T0 + 7200))"
  [ "$(notifications)" = 0 ] || fail "reminded while the captain is away"
  printf 'mode: quiet\n' > "$STATE/.afk-contract"
  captain_attention_reminder_tick "$((T0 + 7201))"
  [ "$(notifications)" = 1 ] || fail "quiet mode, a present captain, was not reminded"
  pass "an away record holds reminders while quiet mode still reminds"
}

test_resolution_cleans_up() {
  reset_case
  local url=https://github.com/o/r/pull/7
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/worker.status"
  printf 'kind=ship\nyolo=off\npr=%s\n' "$url" > "$STATE/ship.meta"
  printf 'done: PR ready\n' > "$STATE/ship.status"
  captain_attention_reminder_tick "$T0"
  [ "$(ledger_ids)" = "decision:worker:api:$T0 review:ship:$url " ] || fail "unexpected items before resolution: $(ledger_ids)"
  printf 'resolved [key=api]: answered\n' >> "$STATE/worker.status"
  fm_pr_url_parse "$url"
  fm_pr_poll_merge_mark_notified "$STATE" ship "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER"
  captain_attention_reminder_tick "$((T0 + 7200))"
  [ "$(notifications)" = 0 ] || fail "a resolved item was still reminded"
  [ ! -s "$LEDGER" ] || fail "resolved items kept ledger rows: $(cat "$LEDGER")"
  printf 'needs-decision [at=%s] [key=api]: again\n' "$((T0 + 7200))" >> "$STATE/worker.status"
  captain_attention_reminder_tick "$((T0 + 7300))"
  [ "$(notifications)" = 0 ] || fail "a reopened decision inherited the old schedule"
  pass "a resolved item is dropped at once and a reopen starts its own schedule"
}

test_failed_delivery_retries() {
  reset_case
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/worker.status"
  printf '1\n' > "$HERDR_RESULT"
  captain_attention_reminder_tick "$((T0 + 7200))" 2>/dev/null
  captain_attention_reminder_tick "$((T0 + 7299))" 2>/dev/null
  [ "$(notifications)" = 1 ] || fail "a failed delivery was retried inside the retry window"
  printf '0\n' > "$HERDR_RESULT"
  captain_attention_reminder_tick "$((T0 + 7500))"
  [ "$(notifications)" = 2 ] || fail "a failed delivery was marked reminded"
  captain_attention_reminder_tick "$((T0 + 7600))"
  [ "$(notifications)" = 2 ] || fail "the retried reminder repeated"
  pass "a failed notification is retried after the retry window, not marked reminded"
}

test_unshown_delivery_retries() {
  reset_case
  printf 'needs-decision [at=%s] [key=api]: choose\n' "$T0" > "$STATE/worker.status"
  printf 'false\n' > "$HERDR_SHOWN"
  captain_attention_reminder_tick "$((T0 + 7200))" 2>/dev/null
  [ "$(notifications)" = 1 ] || fail "a due reminder was not attempted"
  [ "$(cut -f3 "$LEDGER")" = 0 ] || fail "a shown:false reply was marked reminded: $(cat "$LEDGER")"
  captain_attention_reminder_tick "$((T0 + 7499))" 2>/dev/null
  [ "$(notifications)" = 1 ] || fail "a shown:false reply was retried inside the retry window"
  captain_attention_reminder_tick "$((T0 + 7500))" 2>/dev/null
  [ "$(notifications)" = 2 ] || fail "a shown:false reply was not retried after the retry window"
  printf 'true\n' > "$HERDR_SHOWN"
  captain_attention_reminder_tick "$((T0 + 7800))"
  [ "$(notifications)" = 3 ] || fail "a shown:true reply after a shown:false one was not sent"
  [ "$(cut -f3 "$LEDGER")" = "$((T0 + 7800))" ] || fail "a shown:true reply was not marked reminded: $(cat "$LEDGER")"
  captain_attention_reminder_tick "$((T0 + 7900))"
  [ "$(notifications)" = 3 ] || fail "a shown:true reminder repeated inside the interval"
  pass "a shown:false reply counts as not delivered and is retried after the retry window"
}

test_watcher_loop() {
  local dir="$TMP_ROOT/watcher-loop" pid i=0 utc_hour offset
  utc_hour=$(date -u +%H)
  offset=$(( (12 - 10#$utc_hour + 36) % 24 - 12 ))
  mkdir -p "$dir/state" "$dir/config"
  fm_test_track_watcher_state "$dir/state"
  touch "$dir/config/captain-attention-reminders" "$dir/state/home-summary.json"
  printf 'needs-decision [at=1000] [key=api]: choose\n' > "$dir/state/worker.status"
  rm -f -- "$NOTIFY_LOG" "$HERDR_RESULT"
  FM_HOME="$dir" FM_STATE_OVERRIDE="$dir/state" FM_CONFIG_OVERRIDE="$dir/config" \
    TZ="UTC$(( -offset ))" \
    bash "$ROOT/bin/fm-watch.sh" > "$dir/out" 2> "$dir/err" &
  pid=$!
  while [ "$i" -lt 100 ] && [ "$(notifications)" = 0 ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
  sleep 0.5
  kill -0 "$pid" 2>/dev/null || fail "real watcher exited instead of staying silent: $(cat "$dir/err")"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$(notifications)" = 1 ] || fail "real watcher did not send exactly one reminder: $(notifications)"
  [ ! -s "$dir/state/.wake-queue" ] || fail "real watcher queued a wake for a reminder"
  [ ! -s "$dir/out" ] || fail "real watcher printed a wake: $(cat "$dir/out")"
  pass "the actual watcher reminds once and keeps blocking without a wake"
}

fm_test_run test_disabled test_classification test_pr_waits_for_done test_backlog_hold_dedupes_its_task \
  test_repeat_timing test_batching_and_concise_body test_restart_persistence \
  test_window_boundaries test_window_holds_back_until_open test_presence \
  test_resolution_cleans_up test_failed_delivery_retries test_unshown_delivery_retries \
  test_watcher_loop
