#!/bin/sh
# Keeps the Mac awake while a Claude Code session is working.
#   start   (UserPromptSubmit, PreToolUse, PostToolUse): renew this session's lease
#   release (Stop, SessionEnd): drop it
# Each lease lasts LEASE_SECONDS and every hook call renews it, so it also lapses
# on its own if Claude dies without firing Stop. A run is capped at CAP_SECONDS
# from its first start; the next run after a Stop gets a fresh cap.

LEASE_SECONDS=$((15 * 60))
CAP_SECONDS=$((4 * 60 * 60))

mode=$1
sid=$(jq -r '.session_id // empty' 2>/dev/null)
case "$sid" in
  ''|*[!A-Za-z0-9_-]*) exit 0 ;;
esac

dir="$HOME/.claude/state/caffeine"
mkdir -p "$dir" || exit 0
pidf="$dir/$sid.pid"
startf="$dir/$sid.start"
endf="$dir/$sid.end"

is_alive() {
  [ -f "$pidf" ] || return 1
  pid=$(cat "$pidf" 2>/dev/null)
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  ps -p "$pid" -o comm= 2>/dev/null | grep -q caffeinate
}

stop_caffeinate() {
  if is_alive; then
    kill "$pid" 2>/dev/null
  fi
  rm -f "$pidf" "$endf"
}

start_lease() {
  now=$(date +%s)
  [ -f "$startf" ] || echo "$now" > "$startf"
  cap_end=$(( $(cat "$startf") + CAP_SECONDS ))
  if [ "$now" -ge "$cap_end" ]; then
    stop_caffeinate
    return
  fi

  end=$((now + LEASE_SECONDS))
  [ "$end" -gt "$cap_end" ] && end=$cap_end

  # Skip the restart when the running lease already reaches within a minute of the new one.
  if is_alive && [ -f "$endf" ] && [ $((end - $(cat "$endf"))) -lt 60 ]; then
    return
  fi

  stop_caffeinate
  /usr/bin/caffeinate -dimu -t $((end - now)) </dev/null >/dev/null 2>&1 &
  echo $! > "$pidf"
  echo "$end" > "$endf"
}

case "$mode" in
  start) start_lease ;;
  release) stop_caffeinate; rm -f "$startf" ;;
esac
exit 0
