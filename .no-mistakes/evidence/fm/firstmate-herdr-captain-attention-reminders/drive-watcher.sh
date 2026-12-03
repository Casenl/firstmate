#!/usr/bin/env bash
# drive-watcher.sh <lab-home> <secs> <logfile> : run the real bin/fm-watch.sh in
# the lab home with herdr routed to the lab session; herdr calls are logged by a
# pass-through shim that execs the real herdr binary.
LAB=$1 SECS=$2 LOG=$3 WT={run-worktree}
S=$(cat /tmp/fmcap-session)
mkdir -p "$LAB/shim"
cat > "$LAB/shim/herdr" <<SH
#!/bin/sh
out=\$(~/.local/bin/herdr "\$@"); rc=\$?
printf '%s herdr %s -> %s (rc=%s)\n' "\$(date -u +%H:%M:%S)" "\$*" "\$out" "\$rc" >> "$LAB/herdr-calls.log"
printf '%s\n' "\$out"; exit \$rc
SH
chmod +x "$LAB/shim/herdr"
cd "$WT"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE \
  -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_SESSION -u TMUX \
  HERDR_SOCKET_PATH="$HOME/.config/herdr/sessions/$S/herdr.sock" PATH="$LAB/shim:$PATH" \
  FM_HOME="$LAB" FM_POLL=3 ${TZOVR:+TZ=$TZOVR} timeout "$SECS" bin/fm-watch.sh > "$LOG" 2>&1
echo "watcher exit=$?" >> "$LOG"
