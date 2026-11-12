# strata-claude-plugin tests

Smoke tests for [strata-space/strata-claude-plugin](https://github.com/strata-space/strata-claude-plugin), the StrataSpace plugin for Claude Code and Codex.

They live in this repo because the Claude plugin directory accepts only Markdown, text, JSON, YAML and images in a plugin repo from an unverified organization. Moved from the plugin repo at commit `2e05a87`.

## Running locally

Clone this repo next to the plugin repo, or set `PLUGIN_ROOT` to a plugin checkout.

```bash
node --test tests/presentation/*.test.mjs
shellcheck -x tests/*.sh
bash tests/git-mount-gitignore.sh         # any platform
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
