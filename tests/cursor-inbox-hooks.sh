#!/usr/bin/env bash
# Smoke test for the Cursor files of the plugin: cursor/hooks.json and the
# `hooks` field of .cursor-plugin/plugin.json. Replays the exact command of
# every hook entry, and checks that Claude Code, Codex and agy never read
# cursor/hooks.json. The Cursor rows come from the hook reference and are not
# proven live.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" && . "$HERE/_common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

hooks_file="$PLUGIN_ROOT/cursor/hooks.json"
manifest="$PLUGIN_ROOT/.cursor-plugin/plugin.json"
assert_file_exists "$hooks_file"
jq empty "$hooks_file" && ok "cursor/hooks.json is JSON" || fail "cursor/hooks.json is not JSON"

# The manifest names the file. Without the field Cursor reads hooks/hooks.json.
assert_jq_field ".cursor-plugin/plugin.json" '.hooks' './cursor/hooks.json' "$(cat "$manifest")"
if [ ! -e "$PLUGIN_ROOT/hooks/hooks.json" ]; then
  ok "no hooks/hooks.json: the default hook path of Cursor is empty"
else
  fail "hooks/hooks.json exists"
fi
# One version for every manifest.
claude_version="$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
assert_jq_field ".cursor-plugin/plugin.json" '.version' "$claude_version" "$(cat "$manifest")"

# Format of the Cursor hooks file: version 1, then a flat list for each event.
assert_jq_field "cursor/hooks.json" '.version' '1' "$(cat "$hooks_file")"
assert_jq_field "cursor/hooks.json" 'keys | join(",")' 'hooks,version' "$(cat "$hooks_file")"

entries() { # "event|timeout|command" lines
  jq -r '.hooks | to_entries[] | .key as $event | .value[] | [$event, (.timeout | tostring), .command] | join("|")' "$hooks_file"
}
# Each entry runs the CLI and keeps its answer. When the CLI prints nothing,
# the entry prints a fallback: {"continue":true} for beforeSubmitPrompt (a hook
# that can block a prompt) and {} for the others.
core='command -v strata >/dev/null 2>&1 && strata inbox hook --host cursor 2>/dev/null'
want_command() { # fallback
  # shellcheck disable=SC2016
  printf 'out=$(%s); [ -n "$out" ] && printf '"'"'%%s\\n'"'"' "$out" || echo '"'"'%s'"'"'; exit 0' "$core" "$1"
}
fallback_of() { # event
  if [ "$1" = "beforeSubmitPrompt" ]; then printf '%s' '{"continue":true}'; else printf '%s' '{}'; fi
}

# The bind, the tool boundary, the start of a turn and the end of a turn.
actual_set="$(entries | awk -F'|' '{print $1"|"$2}' | sort)"
want_set="$(printf '%s\n' 'afterMCPExecution|5' 'postToolUse|5' 'beforeSubmitPrompt|5' 'stop|1' | sort)"
if [ "$actual_set" = "$want_set" ]; then
  ok "cursor/hooks.json holds afterMCPExecution, postToolUse, beforeSubmitPrompt (timeout 5) and stop (timeout 1)"
else
  fail "cursor/hooks.json entries differ: $actual_set"
fi
commands_ok=1
while IFS='|' read -r event _timeout command; do
  [ "$command" = "$(want_command "$(fallback_of "$event")")" ] || { commands_ok=0; log "  command of $event differs"; }
done < <(entries)
if [ "$commands_ok" = "1" ]; then
  ok "cursor/hooks.json runs the inline command with its fallback for each entry"
else
  fail "cursor/hooks.json command differs from the inline command"
fi
if [ "$(jq '[.hooks[][] | select((.timeout | type) != "number")] | length' "$hooks_file")" = "0" ]; then
  ok "every entry has a numeric timeout (seconds)"
else
  fail "an entry has no numeric timeout"
fi
# A permission hook that prints invalid JSON blocks the tool. A stop hook can
# continue a turn. The plugin has neither a permission event nor a loop_limit
# or failClosed key.
if [ "$(jq '[.hooks | keys[] | select(. == "preToolUse" or . == "beforeMCPExecution" or . == "beforeShellExecution" or . == "beforeReadFile" or . == "subagentStart" or . == "subagentStop")] | length' "$hooks_file")" = "0" ]; then
  ok "cursor/hooks.json has no permission or subagent event"
else
  fail "cursor/hooks.json has a permission or subagent event"
fi
if [ "$(jq '[.hooks[][] | keys[] | select(. == "failClosed" or . == "loop_limit" or . == "matcher")] | length' "$hooks_file")" = "0" ]; then
  ok "no entry has failClosed, loop_limit or matcher"
else
  fail "an entry has failClosed, loop_limit or matcher"
fi

# Claude Code, Codex and agy never read cursor/hooks.json: each names its own
# file, and none names the Cursor file. agy reads the root hooks.json.
assert_jq_field ".claude-plugin/plugin.json" '.hooks' './claude/hooks.json' "$(cat "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
assert_jq_field ".codex-plugin/plugin.json" '.hooks' './codex/hooks.json' "$(cat "$PLUGIN_ROOT/.codex-plugin/plugin.json")"
for other in .claude-plugin/plugin.json .codex-plugin/plugin.json plugin.json; do
  if jq -e '[.. | strings | select(test("cursor/hooks.json"))] | length == 0' "$PLUGIN_ROOT/$other" >/dev/null; then
    ok "$other does not name cursor/hooks.json"
  else
    fail "$other names cursor/hooks.json"
  fi
done
for other in claude/hooks.json codex/hooks.json hooks.json; do
  if grep -q -- '--host cursor' "$PLUGIN_ROOT/$other"; then
    fail "$other has a cursor entry"
  else
    ok "$other has no cursor entry"
  fi
done
if grep -q -E -- '--host (claude-code|codex|agy)' "$hooks_file"; then
  fail "cursor/hooks.json has an entry for another host"
else
  ok "cursor/hooks.json has only cursor entries"
fi

# The plugin directory accepts only md, txt, json, yaml and images.
disallowed="$(find "$PLUGIN_ROOT" \( -path "$PLUGIN_ROOT/.git" -o -path "$PLUGIN_ROOT/.github" \) -prune -o -type f -print \
  | grep -v -i -E '\.(md|txt|json|yaml|yml|png|jpe?g|gif|webp|ico)$' | grep -v -E '/(LICENSE|\.gitignore)$' || true)"
if [ -z "$disallowed" ]; then
  ok "plugin holds only md, txt, json, yaml and image files"
else
  fail "plugin holds a file type that the directory refuses: $disallowed"
fi
if grep -rIl --exclude-dir=.git '^#!' "$PLUGIN_ROOT" | grep -q .; then
  fail "plugin holds a #! line"
else
  ok "plugin holds no #! line"
fi

# Run each entry command with three PATHs: no strata, an older strata that
# rejects `inbox hook`, and a stand-in for the new CLI. The stand-in tests the
# wiring and the snake_case fields that the CLI reads, and it never prints a
# followup_message. The real behavior is in the CLI tests.
base_path="/usr/bin:/bin"
mkdir -p "$tmp/older" "$tmp/working"
printf '#!/bin/sh\necho "error: unrecognized subcommand inbox" >&2\nexit 2\n' >"$tmp/older/strata"
cat >"$tmp/working/strata" <<'STUB'
#!/bin/sh
[ "$1 $2 $3" = "inbox hook --host" ] || exit 2
input="$(cat)"
event="$(printf '%s' "$input" | jq -r .hook_event_name)"
printf '%s %s\n' "$4" "$event" >>"$STUB_CALLS"
printf '%s' "$input" | jq -e 'has("conversation_id") and has("generation_id") and has("hook_event_name")' >/dev/null || exit 3
case "$event" in
  postToolUse) printf '{"additional_context":"tool-boundary"}\n' ;;
  beforeSubmitPrompt) printf '{"continue":true}\n' ;;
  *) printf '{}\n' ;;
esac
exit 0
STUB
chmod +x "$tmp/older/strata" "$tmp/working/strata"

run_entry() { # path command stdin-json: prints the exit status
  local path="$1" command="$2" input="$3" status=0
  printf '%s' "$input" | STUB_CALLS="$tmp/calls" PATH="$path" HOME="$tmp" /bin/sh -c "$command" >"$tmp/out" 2>"$tmp/err" || status=$?
  printf '%s' "$status"
}

while IFS='|' read -r event _timeout command; do
  input="{\"hook_event_name\":\"$event\",\"conversation_id\":\"c1\",\"generation_id\":\"g1\",\"workspace_roots\":[\"/x\"]}"
  for case_name in absent older; do
    case "$case_name" in
      absent) path="$base_path" ;;
      older) path="$tmp/older:$base_path" ;;
    esac
    status="$(run_entry "$path" "$command" "$input")"
    if [ "$status" = "0" ] && [ "$(cat "$tmp/out")" = "$(fallback_of "$event")" ] && [ ! -s "$tmp/err" ]; then
      ok "cursor $event exits 0 and prints its fallback JSON, strata $case_name"
    else
      fail "cursor $event strata $case_name: status $status, stdout $(wc -c <"$tmp/out") bytes, stderr $(wc -c <"$tmp/err") bytes"
    fi
  done
  : >"$tmp/calls"
  status="$(run_entry "$tmp/working:$base_path" "$command" "$input")"
  if [ "$status" = "0" ] && [ "$(cat "$tmp/calls")" = "cursor $event" ] && [ ! -s "$tmp/err" ]; then
    ok "cursor $event called strata once with --host cursor and event $event"
  else
    fail "cursor $event: status $status, strata calls were: $(cat "$tmp/calls")"
  fi
  if [ "$(jq 'has("followup_message")' "$tmp/out")" = "false" ] && jq -e . "$tmp/out" >/dev/null; then
    ok "cursor $event output has no followup_message"
  else
    fail "cursor $event output has a followup_message"
  fi
  case "$event" in
    postToolUse)
      if [ "$(jq -r .additional_context "$tmp/out")" = "tool-boundary" ]; then
        ok "cursor postToolUse passes the snake_case stdin to strata and prints additional_context"
      else
        fail "cursor postToolUse did not print additional_context"
      fi
      ;;
  esac
  # An input without the fields that the CLI reads is refused by the stand-in.
  status="$(run_entry "$tmp/working:$base_path" "$command" "{\"hook_event_name\":\"$event\"}")"
  if [ "$status" = "0" ] && [ "$(cat "$tmp/out")" = "$(fallback_of "$event")" ]; then
    ok "cursor $event exits 0 and prints its fallback JSON when strata rejects the input"
  else
    fail "cursor $event with a bad input: status $status"
  fi
done < <(entries)

# With the claude CLI: the manifest still validates.
if command -v claude >/dev/null 2>&1; then
  if claude plugin validate "$PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1; then
    ok "claude plugin validate passes with the cursor files"
  else
    fail "claude plugin validate failed with the cursor files"
  fi
else
  log "  skip claude plugin validate: claude not on PATH"
fi

summarize
