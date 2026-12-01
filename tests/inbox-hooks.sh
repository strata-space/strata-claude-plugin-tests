#!/usr/bin/env bash
# Smoke test for the inbox watch hooks of the plugin (claude/hooks.json and
# codex/hooks.json). Replays the exact command of every hook entry.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" && . "$HERE/_common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Entries as "event|matcher|timeout|command|host" lines.
entries() {
  jq -r '.hooks | to_entries[] | .key as $event | .value[] | .matcher as $matcher
    | .hooks[] | [$event, ($matcher // ""), (.timeout | tostring), .command] | join("|")' "$1"
}

expect_set() {
  local label="$1" file="$2" host="$3" expected="$4" actual
  actual=$(entries "$file" | awk -F'|' '{print $1"|"$2"|"$3}' | sort)
  if [ "$actual" = "$(printf '%s\n' "$expected" | sort)" ]; then
    ok "$label holds exactly the bind, deliver, start-of-turn and passive entries"
  else
    fail "$label entries differ: $actual"
  fi
  local want="command -v strata >/dev/null 2>&1 && strata inbox hook --host $host 2>/dev/null; exit 0"
  if [ "$(entries "$file" | awk -F'|' '{print $4}' | sort -u)" = "$want" ]; then
    ok "$label runs the inline command for $host"
  else
    fail "$label command differs from the inline command"
  fi
}

claude_file="$PLUGIN_ROOT/claude/hooks.json"
codex_file="$PLUGIN_ROOT/codex/hooks.json"
assert_file_exists "$claude_file"
assert_file_exists "$codex_file"

expect_set claude/hooks.json "$claude_file" claude-code \
'PostToolUse|mcp__.*__inbox_read|5
PostToolBatch||5
UserPromptSubmit||5
Stop||1
StopFailure||1
SessionEnd||1'
expect_set codex/hooks.json "$codex_file" codex \
'PostToolUse||5
UserPromptSubmit||5
Stop||1
Interrupt||1'

for file in "$claude_file" "$codex_file"; do
  bad=$(jq -r '[.hooks[][].hooks[] | select(.type != "command")] | length' "$file")
  if [ "$bad" = "0" ]; then ok "$file: every entry has type command"; else fail "$file: $bad entries are not type command"; fi
done

# The manifests point at the hook files.
assert_jq_field ".claude-plugin/plugin.json" '.hooks' './claude/hooks.json' "$(cat "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
assert_jq_field ".codex-plugin/plugin.json" '.hooks' './codex/hooks.json' "$(cat "$PLUGIN_ROOT/.codex-plugin/plugin.json")"

# The plugin directory refuses a script, a program or a #! line.
if find "$PLUGIN_ROOT" -path "$PLUGIN_ROOT/.git" -prune -o -type f \( -name '*.sh' -o -perm -u+x \) -print | grep -q .; then
  fail "plugin holds a script or an executable file"
else
  ok "plugin holds no script file"
fi
if grep -rIl --exclude-dir=.git '^#!' "$PLUGIN_ROOT" | grep -q .; then
  fail "plugin holds a #! line"
else
  ok "plugin holds no #! line"
fi

# Run every entry command with three PATHs: no strata, an older strata that
# rejects `inbox hook`, and a stand-in for the new CLI. The stand-in follows
# the contract of `strata inbox hook`: it reads the hook JSON on stdin, prints
# one line for a deliver event and nothing for an end-of-turn event.
base_path="/usr/bin:/bin"
mkdir -p "$tmp/older" "$tmp/working"
printf '#!/bin/sh\necho "error: unrecognized subcommand inbox" >&2\nexit 2\n' >"$tmp/older/strata"
cat >"$tmp/working/strata" <<'STUB'
#!/bin/sh
[ "$1 $2 $3" = "inbox hook --host" ] || exit 2
event="$(jq -r .hook_event_name)"
printf '%s %s\n' "$4" "$event" >>"$STUB_CALLS"
case "$event" in
  PostToolUse | PostToolBatch | UserPromptSubmit) printf '{"host":"%s","event":"%s"}\n' "$4" "$event" ;;
esac
exit 0
STUB
chmod +x "$tmp/older/strata" "$tmp/working/strata"

run_entry() { # path command stdin-json: prints the exit status
  local path="$1" command="$2" input="$3" status=0
  printf '%s' "$input" | STUB_CALLS="$tmp/calls" PATH="$path" HOME="$tmp" /bin/sh -c "$command" >"$tmp/out" 2>"$tmp/err" || status=$?
  printf '%s' "$status"
}

for file in "$claude_file" "$codex_file"; do
  name="$(basename "$(dirname "$file")")"
  host=claude-code
  [ "$name" = codex ] && host=codex
  while IFS='|' read -r event _matcher _timeout command; do
    input="{\"hook_event_name\":\"$event\"}"
    for case_name in absent older; do
      case "$case_name" in
        absent) path="$base_path" ;;
        older) path="$tmp/older:$base_path" ;;
      esac
      status="$(run_entry "$path" "$command" "$input")"
      if [ "$status" = "0" ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then
        ok "$name $event exits 0 with no output, strata $case_name"
      else
        fail "$name $event strata $case_name: status $status, stdout $(wc -c <"$tmp/out") bytes, stderr $(wc -c <"$tmp/err") bytes"
      fi
    done
    : >"$tmp/calls"
    status="$(run_entry "$tmp/working:$base_path" "$command" "$input")"
    if [ "$(cat "$tmp/calls")" = "$host $event" ]; then
      ok "$name $event called strata once with --host $host and event $event"
    else
      fail "$name $event: strata calls were: $(cat "$tmp/calls")"
    fi
    case "$event" in
      Stop | StopFailure | SessionEnd | Interrupt)
        if [ "$status" = "0" ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then
          ok "$name $event (passive) prints nothing"
        else
          fail "$name $event (passive) printed output or failed: status $status"
        fi
        ;;
      *)
        if [ "$status" = "0" ] && [ "$(jq -r .host "$tmp/out")" = "$host" ] && [ "$(jq -r .event "$tmp/out")" = "$event" ] && [ ! -s "$tmp/err" ]; then
          ok "$name $event passes stdin and --host $host to strata"
        else
          fail "$name $event did not reach strata with --host $host: status $status"
        fi
        ;;
    esac
  done < <(entries "$file")
done

summarize
