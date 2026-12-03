Bash style rules, code style, and documentation conventions for sys-unconfigure, with examples.

## Language and Runtime

- **Bash 4+** (uses arrays, `[[ ]]`, and the `printf '%(fmt)T'` time builtin).
  Follows the shebang, error-handling, and style rules in **Bash Scripts**
  below.
- No external dependencies beyond coreutils, `systemd`/`journalctl`, and
  whatever privilege-escalation tool is already on the host.

## Bash Scripts

All Bash scripts must:

- Use `#!/bin/bash` as the shebang — not `#!/usr/bin/env bash` or `#!/bin/sh`.
  Write bash-specific code; there is no benefit to POSIX-only constructs under
  a bash shebang.
- Pass [`shellcheck`](https://www.shellcheck.net/) with no warnings or errors.
- Be formatted with [`shfmt`](https://github.com/mvdan/sh) (`shfmt -i 2 -ci`).
  Indentation is 2 spaces.
- Follow the [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html).
- **Do not use `set -eo pipefail`.**  Manage error handling explicitly:
  - Use an `err()` helper (writes a timestamped message to stderr).
  - Use a `die()` helper (calls `err "$1"`, then `exit 1`).
  - Propagate and check exit codes where they matter; use `|| true` only when
    a non-zero exit is genuinely ignorable.
- **Prefer keywords > built-ins > external programs** (in that order of
  preference) — keywords are fastest and most featureful.
- Use `[[ … ]]` for string/file conditionals (keyword, not built-in `[`).
- Use `(( … ))` for all integer arithmetic and comparisons — never
  `[[ x -eq y ]]` or `[ x -gt y ]`:
  ```bash
  # Correct
  if (( foo > 1 )); then …
  ((foo++))

  # Incorrect
  if [[ "${foo}" -gt 1 ]]; then …
  let "foo=foo+1"
  ```
- Use `$()` for command substitution, never backticks.
- Use bash arrays instead of space-delimited strings where applicable.
- Place no executable code between function definitions.
- Label / document functions.
- Define a `main()` function and guard invocation with `BASH_SOURCE` so the
  script can be sourced without executing:
  ```bash
  if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
  fi
  ```
- Separate `local` declarations from command-substitution assignments to
  preserve meaningful exit codes:
  ```bash
  # Good
  local my_var
  my_var="$(some_command)" || die "some_command failed"

  # Bad — local masks the exit status of some_command
  local my_var="$(some_command)"
  ```
- Quote all variable expansions unless word-splitting or globbing is
  intentional.
- **Prefer heredocs over multiple `printf`/`echo` calls** for multi-line
  output. Use a single `cat <<EOF … EOF` block instead of repeating `printf`
  on every line:
  ```bash
  # Good
  cat <<EOF
  Blocking process (PID: ${pid})
    User : ${user}
    Kill : kill -9 ${pid}
  EOF

  # Bad
  printf 'Blocking process (PID: %s)\n' "${pid}"
  printf '  User : %s\n' "${user}"
  printf '  Kill : kill -9 %s\n' "${pid}"
  ```

## Code Style

Covered by **Bash Scripts** above, plus one project-specific case: the
glob-expansion lines in `host_cleanup()`'s removal loop are intentionally
unquoted, marked with `# shellcheck disable=SC2086` attached to the line it
explains — don't "fix" those by quoting.

## Documentation Conventions

This script must stay distro-agnostic in framing as well as in code —
README/AGENTS.md text should talk about "systemd Linux distros," not any
one distro by name, and new cleanup steps should default to being gated
rather than assumed universal. Concrete per-distro notes (e.g. which tools
exist on which distro) are still useful and belong in comments/docs — that's
factual, not framing bias.
