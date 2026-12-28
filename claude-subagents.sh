#!/bin/sh
# Claude Code hook: keeps one small file per running subagent for Herdr's agents list.
#
#   ~/.local/state/agent-subagents/<herdr terminal>/<session>.<agent>.json
#   {id, session, source, name, type, depth, background, pid, started, last, doing, detail}
#
# started/last are epoch milliseconds, `last` is the latest sign of life, `doing` is the tool
# running now (null between tools). The file goes away when the subagent ends. The reader
# knows nothing about Claude: another agent's hook only has to write the same files.

[ -n "$HC_TERMINAL_ID" ] || exit 0
case "$HC_TERMINAL_ID" in *[!A-Za-z0-9_-]*) exit 0 ;; esac
dir="$HOME/.local/state/agent-subagents/$HC_TERMINAL_ID"

input=$(cat)
# Runs on every tool call, so leave early when there is nothing to track.
case "$input" in
  *'"hook_event_name":"SubagentStart"'*) mkdir -p "$dir" || exit 0 ;;
  *) [ -d "$dir" ] || exit 0 ;;
esac

eval "$(printf '%s' "$input" | jq -r '@sh "event=\(.hook_event_name // "") sid=\(.session_id // "") agent=\(.agent_id // "") transcript=\(.transcript_path // "")"' 2>/dev/null)"
case "$sid" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
case "$agent" in *[!A-Za-z0-9_@-]*) exit 0 ;; esac
file="$dir/$sid.$agent.json"

put() { # stdin -> file, atomically; the dot keeps half-written files out of the reader's way
  tmp="$dir/.$agent.$$"
  if cat > "$tmp" && [ -s "$tmp" ]; then mv -f "$tmp" "$file"; else rm -f "$tmp"; fi
}

claude_pid() {
  p=$PPID
  while [ "${p:-0}" -gt 1 ]; do
    case "$(ps -o comm= -p "$p")" in *claude*) echo "$p"; return ;; esac
    p=$(ps -o ppid= -p "$p" | tr -d ' ')
  done
  echo 0
}

each() { # each <jq filter that is true for records to drop>, over this session's records
  for f in "$dir/$sid".*.json; do
    [ -f "$f" ] || continue
    printf '%s' "$input" | jq -e --slurpfile r "$f" "$1" >/dev/null 2>&1 && rm -f "$f"
  done
}

case "$event" in
  SubagentStart)
    [ -n "$agent" ] || exit 0
    printf '%s' "$input" | jq -c --argjson pid "$(claude_pid)" '
      (now * 1000 | floor) as $now | {
        id: .agent_id, session: .session_id, source: "claude",
        name: null, type: .agent_type, depth: 1, background: false, pid: $pid, started: $now, last: $now, doing: null, detail: null }' | put
    ;;
  PreToolUse|PostToolUse|PostToolUseFailure)
    # Only touch a known subagent: a late tool event must not bring back a finished one.
    [ -n "$agent" ] && [ -f "$file" ] || exit 0
    # Claude writes the description to this file just after SubagentStart, so pick it up here.
    meta=$(jq -c . "${transcript%.jsonl}/subagents/agent-$agent.meta.json" 2>/dev/null)
    printf '%s' "$input" | jq -c --slurpfile r "$file" --argjson meta "${meta:-null}" '
      (.hook_event_name == "PreToolUse") as $pre | (.tool_input // {}) as $in
      | $r[0] + (if $meta then { name: $meta.description, depth: ($meta.spawnDepth // 1),
          background: ($meta.requestShape == "background") } else {} end)
        + { last: (now * 1000 | floor), doing: (if $pre then .tool_name else null end),
          detail: (if $pre then ($in.description // $in.command // $in.file_path // $in.pattern // $in.url // null
            | if . then tostring[0:120] else null end) else null end) }' | put
    ;;
  SubagentStop)
    [ -n "$agent" ] && rm -f "$file"
    ;;
  Stop)
    # Killed or failed subagents may never report a stop, so compare with what Claude says is running.
    # That list may leave out subagents of subagents: those stay as long as any subagent runs.
    each '[.background_tasks[]? | select(.type == "subagent") | .id] as $run | $r[0]
      | (.id | IN($run[]) | not) and (.depth <= 1 or ($run | length) == 0)'
    ;;
  Interrupt)
    each '$r[0] | .depth <= 1 and (.background | not)'
    ;;
  SessionEnd)
    rm -f "$dir/$sid".*.json
    ;;
  SessionStart)
    # Leftovers of a Claude that died without a SessionEnd. Other live sessions can share the terminal.
    for f in "$dir"/*.json; do
      [ -f "$f" ] || continue
      pid=$(jq -r '.pid // 0' "$f" 2>/dev/null)
      [ "${pid:-0}" -gt 1 ] && kill -0 "$pid" 2>/dev/null || rm -f "$f"
    done
    ;;
esac
exit 0
