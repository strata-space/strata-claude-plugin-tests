# strata-claude-plugin tests

Smoke tests for [strata-space/strata-claude-plugin](https://github.com/strata-space/strata-claude-plugin), the StrataSpace plugin for Claude Code and Codex.

They live in this repo because the Claude plugin directory accepts only Markdown, text, JSON, YAML and images in a plugin repo from an unverified organization. Moved from the plugin repo at commit `2e05a87`.

## Running locally

Clone this repo next to the plugin repo, or set `PLUGIN_ROOT` to a plugin checkout.

```bash
node --test tests/presentation/*.test.mjs
shellcheck -x tests/*.sh
bash tests/git-mount-gitignore.sh         # any platform
bash tests/inbox-hooks.sh                 # any platform, needs jq
bash tests/agy-inbox-hooks.sh             # any platform, needs jq (uses agy and claude when present)
bash tests/cursor-inbox-hooks.sh          # any platform, needs jq (uses claude when present)
bash tests/snapshot-fallback.sh           # any platform with strata CLI
bash tests/unmount-lifecycle.sh           # any platform with strata CLI
bash tests/permission-denied.sh           # any platform with strata CLI
bash tests/macos-first-mount.sh           # macOS 15.4+
bash tests/linux-debian-first-mount.sh    # Ubuntu / Debian
bash tests/linux-fedora-first-mount.sh    # Fedora
bash tests/linux-arch-first-mount.sh      # Arch
```

Release rehearsal against a freshly generated platform manifest:

```bash
STRATA_DOCS_MANIFEST=/path/to/aidocs/packages/shared/src/generated/docs-manifest.json node --test tests/presentation/compatibility.test.mjs
```

See [the import rehearsal](tests/presentation/import.md) for fresh agent runs.

CI runs against the plugin's `main` on every push here and daily. Run the workflow by hand with `plugin_ref` to test a plugin branch.

## Conventions

`tests/_common.sh` provides `ok`, `fail`, `assert_cmd_present`, `assert_file_exists`, `assert_jq_field`, and `summarize`, and sets `PLUGIN_ROOT`. Every smoke script:

1. `set -euo pipefail` at the top.
2. Sources `_common.sh` via `HERE="$(cd "$(dirname "$0")" && pwd)" && . "$HERE/_common.sh"`.
3. Uses `mktemp -d` with a `trap … EXIT` cleanup. Never writes into either repo or `$HOME` outside a temp dir.
4. Ends with `summarize`, which exits non-zero if any `fail` was recorded.

When adding an assertion, replay the exact bash snippet from the relevant plugin `SKILL.md` rather than reimplementing the logic. The point is to catch drift between the runbook and the test.
