# AGENTS.md

`sys-unconfigure` is a single-file Bash script that strips host-identity and
history state (shell history, SSH host keys, machine ID, leases, logs, daemon
state) from a systemd Linux system so it can be imaged as a clean template,
then shuts the host down. It is distro-agnostic: no assumptions beyond systemd.

## Hard rules

- The script shuts the host down at the end. That is intended; never add a
  flag to skip it without asking the user.
- Only commit or tag when explicitly asked. Never `git push` unless asked.
- Do not run the bats suite as root (it would overwrite `/etc/machine-id`, `/etc/hostname`).
- Stay distro-agnostic in code and docs: say "systemd Linux distros"; gate
  distro-specific steps behind `[[ -e ... ]]` / `command -v`.
- No `set -e`/`pipefail`: check commands explicitly with `|| err` or `|| die`.
- Any new function called from `host_cleanup` must be added to the
  `declare -f host_cleanup err die` list in `main()`.
- Don't quote the intentionally unquoted globs marked `shellcheck disable=SC2086`.
- Keep `kill -9 "${caller_shell_pid}"` after `shutdown -fP now`, never before.

## Commands

- Test: `bats test/sys-unconfigure.bats`
- Lint: `shellcheck sys-unconfigure`
- Format: `shfmt -i 2 -ci sys-unconfigure`

## Layout

- `sys-unconfigure` - the whole script, self-contained, no build step
- `test/sys-unconfigure.bats` - bats suite
- `README.md` - user docs; `.scratch/` - gitignored throwaway

## Bash rules

- Shebang `#!/bin/bash`; Bash 4+; shellcheck-clean; shfmt `-i 2 -ci`; Google style.
- Prefer keywords > builtins > externals; `[[ ]]` for strings/files, `(( ))` for integers.
- `$()` not backticks; arrays not space-delimited strings; quote expansions.
- Declare `local x` separately from `x="$(cmd)"`.
- Heredoc (`cat <<EOF`) over repeated `printf`/`echo`.
- Document functions; no executable code between function definitions.
- `main()` guarded by `BASH_SOURCE` check so the script can be sourced.

## Read when relevant

| Situation | Path |
|---|---|
| Changing any function, the sourcing guard, or escalation | docs/dev/architecture.md |
| Adding a cleanup step or helper, or touching `kill`/`shutdown` | docs/dev/pitfalls.md |
| Writing or changing tests | docs/dev/testing.md |
| Style examples, doc wording rules | docs/dev/conventions.md |
| Cutting a release or tagging | docs/dev/release.md |
