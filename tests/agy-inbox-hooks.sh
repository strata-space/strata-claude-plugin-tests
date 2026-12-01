#!/usr/bin/env bash
# Smoke test for the Antigravity CLI (agy) files of the plugin: plugin.json,
# hooks.json and mcp_config.json at the repository root. Replays the exact
# command of every hook entry, and checks that the Claude Code and Codex
# manifests never name the root hooks.json.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" && . "$HERE/_common.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

plugin_file="$PLUGIN_ROOT/plugin.json"
hooks_file="$PLUGIN_ROOT/hooks.json"
mcp_file="$PLUGIN_ROOT/mcp_config.json"
for file in "$plugin_file" "$hooks_file" "$mcp_file"; do
  assert_file_exists "$file"
  jq empty "$file" && ok "$(basename "$file") is JSON" || fail "$(basename "$file") is not JSON"
done

# The names that the CLI accepts: server `strata_strata` is the plugin name
# `strata`, an underscore, and the server key `strata`.
assert_jq_field "plugin.json" '.name' 'strata' "$(cat "$plugin_file")"
assert_jq_field "mcp_config.json" '.mcpServers | keys | join(",")' 'strata' "$(cat "$mcp_file")"
# The endpoint is the one of .mcp.json: read from that file, never a copy.
assert_jq_field "mcp_config.json" '.mcpServers.strata.url' "$(jq -r '.mcpServers.strata.url' "$PLUGIN_ROOT/.mcp.json")" "$(cat "$mcp_file")"

# One version for every manifest.
claude_version="$(jq -r .version "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
assert_jq_field "plugin.json" '.version' "$claude_version" "$(cat "$plugin_file")"

# Entries as "event|matcher|timeout|command" lines. `agy` has a group form for
# the tool events and a flat form for the others. This plugin uses only the
# flat form.
entries() {
  jq -r '.[] | to_entries[] | select(.key != "enabled") | .key as $event
    | .value[] | [$event, "", (.timeout | tostring), .command, (.type // "command")] | join("|")' "$hooks_file"
}

want_command='command -v strata >/dev/null 2>&1 && strata inbox hook --host agy 2>/dev/null; exit 0'
actual_set="$(entries | awk -F'|' '{print $1"|"$3}' | sort)"
# PreInvocation is the non-passive entry and has its timeout of 5 seconds.
# Stop is passive and has 1 second. The default of `agy` is 30 seconds.
if [ "$actual_set" = "$(printf '%s\n' 'PreInvocation|5' 'Stop|1' | sort)" ]; then
  ok "hooks.json holds exactly PreInvocation (timeout 5) and Stop (timeout 1)"
else
  fail "hooks.json entries differ: $actual_set"
fi
if [ "$(entries | awk -F'|' '{print $4}' | sort -u)" = "$want_command" ]; then
  ok "hooks.json runs the inline command for agy"
else
  fail "hooks.json command differs from the inline command"
fi
if [ "$(entries | awk -F'|' '{print $5}' | sort -u)" = "command" ]; then
  ok "every entry has type command"
else
  fail "an entry is not type command"
fi
# Every entry has a timeout in seconds: a missing one would mean 30 seconds.
if [ "$(jq '[.. | objects | select(has("command")) | select((.timeout | type) != "number")] | length' "$hooks_file")" = "0" ]; then
  ok "every entry has a numeric timeout"
else
  fail "an entry has no numeric timeout"
fi
# agy skips a hook group with "enabled": false, so the watch would be gone.
if [ "$(jq '[.[] | select(has("enabled")) | select(.enabled != true)] | length' "$hooks_file")" = "0" ] \
  && [ "$(jq '[.[] | select(type != "object")] | length' "$hooks_file")" = "0" ]; then
  ok "no hook group is disabled (enabled is absent or true)"
else
  fail "a hook group has enabled other than absent or true"
fi
# A PreToolUse hook that prints nothing denies the tool call.
if [ "$(jq '[.. | objects | keys[]? | select(. == "PreToolUse" or . == "PostToolUse")] | length' "$hooks_file")" = "0" ]; then
  ok "hooks.json has no PreToolUse or PostToolUse entry"
else
  fail "hooks.json has a tool event entry"
fi

# Claude Code and Codex never read the root hooks.json: each manifest names
# its own hook file, and neither names the root one. The default path of both
# hosts is hooks/hooks.json, so that file must not exist either.
assert_jq_field ".claude-plugin/plugin.json" '.hooks' './claude/hooks.json' "$(cat "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
assert_jq_field ".codex-plugin/plugin.json" '.hooks' './codex/hooks.json' "$(cat "$PLUGIN_ROOT/.codex-plugin/plugin.json")"
if [ ! -e "$PLUGIN_ROOT/hooks/hooks.json" ]; then
  ok "no hooks/hooks.json: the default hook path of Claude Code and Codex is empty"
else
  fail "hooks/hooks.json exists: Claude Code and Codex would read it"
fi
for manifest in .claude-plugin/plugin.json .codex-plugin/plugin.json .cursor-plugin/plugin.json; do
  if jq -e '[.. | strings | select(. == "./hooks.json" or . == "hooks.json")] | length == 0' "$PLUGIN_ROOT/$manifest" >/dev/null; then
    ok "$manifest does not name the root hooks.json"
  else
    fail "$manifest names the root hooks.json"
  fi
done
# agy does not read the files of the other hosts.
for other in claude/hooks.json codex/hooks.json; do
  if [ "$(jq -r 'keys | join(",")' "$PLUGIN_ROOT/$other")" = "hooks" ]; then
    ok "$other has the shape of the other hosts (top key hooks)"
  else
    fail "$other has an unexpected shape"
  fi
done

# The plugin directory accepts only md, txt, json, yaml and images (png, jpg,
# gif, webp, ico), and refuses an executable file or a #! line.
disallowed="$(find "$PLUGIN_ROOT" \( -path "$PLUGIN_ROOT/.git" -o -path "$PLUGIN_ROOT/.github" \) -prune -o -type f -print \
  | grep -v -i -E '\.(md|txt|json|yaml|yml|png|jpe?g|gif|webp|ico)$' | grep -v -E '/(LICENSE|\.gitignore)$' || true)"
# A package-manager config is refused even with a .json name.
disallowed="$disallowed$(find "$PLUGIN_ROOT" -path "$PLUGIN_ROOT/.git" -prune -o -type f \( -name 'package*.json' -o -name 'tsconfig*.json' -o -name 'composer.json' \) -print)"
if [ -z "$disallowed" ]; then
  ok "plugin holds only md, txt, json, yaml and image files"
else
  fail "plugin holds a file type that the directory refuses: $disallowed"
fi
if find "$PLUGIN_ROOT" -path "$PLUGIN_ROOT/.git" -prune -o -type f -perm -u+x -print | grep -q .; then
  fail "plugin holds an executable file"
else
  ok "plugin holds no executable file"
fi
if grep -rIl --exclude-dir=.git '^#!' "$PLUGIN_ROOT" | grep -q .; then
  fail "plugin holds a #! line"
else
  ok "plugin holds no #! line"
fi

# Run each entry command with three PATHs: no strata, an older strata that
# rejects `inbox hook`, and a stand-in for the new CLI. The stand-in tests the
# wiring and one part of the contract: it needs the camelCase fields that the
# CLI reads, and it answers invocationNum 0 (start of a turn) differently from
# invocationNum 1 or more (a tool boundary). The real behavior is in the CLI
# tests.
base_path="/usr/bin:/bin"
mkdir -p "$tmp/older" "$tmp/working"
printf '#!/bin/sh\necho "error: unrecognized subcommand inbox" >&2\nexit 2\n' >"$tmp/older/strata"
cat >"$tmp/working/strata" <<'STUB'
#!/bin/sh
[ "$1 $2 $3" = "inbox hook --host" ] || exit 2
input="$(cat)"
event="$(printf '%s' "$input" | jq -r .hookEventName)"
printf '%s %s\n' "$4" "$event" >>"$STUB_CALLS"
# The fields that the CLI reads from the input of agy.
printf '%s' "$input" | jq -e 'has("conversationId") and has("hookEventName") and has("invocationNum") and has("transcriptPath")' >/dev/null || exit 3
case "$event" in
  PreInvocation)
    if [ "$(printf '%s' "$input" | jq -r .invocationNum)" = "0" ]; then
      role="turn-start"
    else
      role="tool-boundary"
    fi
    printf '{"injectSteps":[{"systemMessage":{"systemMessage":"%s"}}]}\n' "$role"
    ;;
esac
exit 0
STUB
chmod +x "$tmp/older/strata" "$tmp/working/strata"

run_entry() { # path command stdin-json: prints the exit status
  local path="$1" command="$2" input="$3" status=0
  printf '%s' "$input" | STUB_CALLS="$tmp/calls" PATH="$path" HOME="$tmp" /bin/sh -c "$command" >"$tmp/out" 2>"$tmp/err" || status=$?
  printf '%s' "$status"
}

while IFS='|' read -r event _matcher _timeout command _type; do
  input="{\"hookEventName\":\"$event\",\"conversationId\":\"c1\",\"invocationNum\":0,\"initialNumSteps\":1,\"transcriptPath\":\"/x/c1/.system_generated/logs/transcript_full.jsonl\"}"
  for case_name in absent older; do
    case "$case_name" in
      absent) path="$base_path" ;;
      older) path="$tmp/older:$base_path" ;;
    esac
    status="$(run_entry "$path" "$command" "$input")"
    if [ "$status" = "0" ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then
      ok "agy $event exits 0 with no output, strata $case_name"
    else
      fail "agy $event strata $case_name: status $status, stdout $(wc -c <"$tmp/out") bytes, stderr $(wc -c <"$tmp/err") bytes"
    fi
  done
  : >"$tmp/calls"
  status="$(run_entry "$tmp/working:$base_path" "$command" "$input")"
  if [ "$(cat "$tmp/calls")" = "agy $event" ]; then
    ok "agy $event called strata once with --host agy and event $event"
  else
    fail "agy $event: strata calls were: $(cat "$tmp/calls")"
  fi
  case "$event" in
    Stop)
      if [ "$status" = "0" ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then
        ok "agy $event (passive) prints nothing"
      else
        fail "agy $event (passive) printed output or failed: status $status"
      fi
      ;;
    *)
      if [ "$status" = "0" ] && [ "$(jq -r '.injectSteps[0].systemMessage.systemMessage' "$tmp/out")" = "turn-start" ] && [ ! -s "$tmp/err" ]; then
        ok "agy $event passes the camelCase stdin to strata and prints its injectSteps output"
      else
        fail "agy $event did not reach strata: status $status"
      fi
      ;;
  esac
  if [ "$event" = "PreInvocation" ]; then
    later="${input/\"invocationNum\":0/\"invocationNum\":2}"
    status="$(run_entry "$tmp/working:$base_path" "$command" "$later")"
    if [ "$status" = "0" ] && [ "$(jq -r '.injectSteps[0].systemMessage.systemMessage' "$tmp/out")" = "tool-boundary" ]; then
      ok "agy PreInvocation with invocationNum 2 reaches strata as a tool boundary"
    else
      fail "agy PreInvocation with invocationNum 2: status $status"
    fi
    # An input without the fields that the CLI reads is refused by the stand-in.
    status="$(run_entry "$tmp/working:$base_path" "$command" '{"hookEventName":"PreInvocation"}')"
    if [ "$status" = "0" ] && [ ! -s "$tmp/out" ]; then
      ok "agy hook exits 0 and prints nothing when strata rejects the input"
    else
      fail "agy hook with a bad input: status $status"
    fi
  fi
done < <(entries)

# With the agy CLI: the loader reads the hooks file and the MCP file, and
# reports no error. Skipped without agy on PATH.
if command -v agy >/dev/null 2>&1; then
  report="$tmp/validate.json"
  if agy plugin validate "$PLUGIN_ROOT" --json >"$report" 2>/dev/null; then
    ok "agy plugin validate passes on the plugin root"
  else
    fail "agy plugin validate failed on the plugin root"
  fi
  assert_jq_field "agy validate" '.components.hooks' '1' "$(cat "$report")"
  assert_jq_field "agy validate" '.components.mcpServers' '1' "$(cat "$report")"
  assert_jq_field "agy validate" '[.findings[] | select(.severity == "error")] | length' '0' "$(cat "$report")"
  if jq -e '[.findings[] | select(.file == "hooks.json")] | length == 0' "$report" >/dev/null; then
    ok "agy reports nothing on hooks.json"
  else
    fail "agy reports a finding on hooks.json"
  fi
else
  log "  skip agy plugin validate: agy not on PATH"
fi

# With the claude CLI: the manifest still validates.
if command -v claude >/dev/null 2>&1; then
  if claude plugin validate "$PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1; then
    ok "claude plugin validate passes with the agy files at the root"
  else
    fail "claude plugin validate failed with the agy files at the root"
  fi
else
  log "  skip claude plugin validate: claude not on PATH"
fi

summarize
