# AGENTS.md

Developer and AI-agent reference for `sys-unconfigure`.

## Project Overview

`sys-unconfigure` is a single-file Bash script that strips host-identity and
history state from a Linux system so it can be captured as a clean VM,
container, or cloud image template. It removes shell history, SSH host keys,
the machine ID, network leases, logs, and various daemon state files, then
shuts the host down so it's ready to be imaged.

It targets **any Linux distro running systemd** — nothing in the script
assumes a specific distro, package manager, or init system beyond that.
Distro-specific cleanup steps (e.g. `transactional-update`, `rpm-ostree`) are
gated behind existence checks so they're no-ops on distros that don't have
them, rather than being skipped or hard-coded to one distro's paths.

## Repository Layout

```
sys-unconfigure   Main script (single file, fully self-contained)
test/             Bats test suite (see Testing below)
AGENTS.md         This file
README.md         User-facing docs
LICENSE           MIT
scratch/          Throwaway files and notes (gitignored)
```

The script requires no external files at runtime and has no build step —
it's deployed by copying the one file.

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

## Architecture

### `err()` / `die()`

Top-level helpers per the Bash Scripts error-handling rule: `err` writes a
timestamped message to stderr, `die` does that and exits 1. Used throughout
`local_cleanup`/`host_cleanup` in place of relying on `set -e`. Because
`host_cleanup` can run in a separate `bash -c` invocation under privilege
escalation, both must be spliced into that invocation alongside
`host_cleanup` itself — see `main()` below.

### `local_cleanup()`

Clears the *invoking* shell's in-memory and on-disk history, so the command
used to launch the script never lingers in a history file. Only runs when
the script is sourced (see the invocation guard at the bottom of the file) —
a child process can't affect its parent shell's history, so there's no point
attempting this when the script is executed directly. In that case,
`host_cleanup` closes the same gap another way: it kills the invoking shell
outright once cleanup finishes (see below).

### `host_cleanup()`

The actual image-cleaning logic. Defines a local `log()` helper that
switches format depending on `PPID`: plain output when run as a direct
child of init (e.g. launched by a systemd unit, whose journal already
timestamps output), timestamped output otherwise. Everything it removes:

- Shell/tool history: `.bash_history`, `.viminfo`, `.nmcli-history` for
  root and every user under `/home`.
- Host identity: machine ID, SSH host keys, hostname, `resolv.conf`, the
  dynamic `127.0.1.1` hosts entry.
- Network state: systemd-networkd config and DHCP leases.
- Logs: `/var/log/*` truncated in place (not deleted — preserves
  permissions/ownership and anything watching the path), journal rotated
  and vacuumed.
- Daemon state that's meaningless on a fresh boot: chrony drift/RTC files,
  systemd timesync clock, systemd random-seed, coredumps, linger state,
  catalog database, `machine-info`.
- **Distro-specific, no-op elsewhere**: YaST logs at `/var/log/YaST2`
  (openSUSE) sit in the same array as the universal paths — harmless
  because a non-matching literal path is simply not found by `rm -rf`.
  `transactional-update` state (openSUSE MicroOS/Aeon) and `rpm-ostree`
  state (Fedora Silverblue/CoreOS) are explicitly existence-gated instead,
  since those are whole-directory `rm -rf */` wipes worth guarding
  visibly. Systemd-boot random seed and boot entries are likewise gated
  on `/boot/loader` existing — GRUB hosts have nothing there to remove.
  If `snapper` is on `PATH`, every configured snapper config (`snapper
  --machine-readable csv list-configs`) has all of its snapshots deleted
  (`snapper -c <config> delete <numbers...>`), skipping snapshot `0` —
  that number is the pseudo-entry for current live state, not a real
  snapshot, and `snapper delete` rejects it anyway. This uses snapper's
  own CLI rather than deleting `.snapshots/` directly, so btrfs
  subvolumes and snapper's own bookkeeping stay consistent.

When adding a new cleanup step for a tool or path that isn't universal
across systemd distros, follow the existing pattern: gate it behind an
`if [[ -e ... ]]` / `command -v` check rather than assuming it's present.

Ends by printing an abort notice, counting down, and calling
`shutdown -fP now` — this is intentional and not a bug to "fix" with a flag;
see Common Pitfalls. No `SIGINT` trap is set, so Ctrl+C during the countdown
genuinely aborts (default signal handling kills the whole pipeline before
`shutdown` ever runs) — the printed message isn't aspirational.

After `shutdown -fP now` is issued, if the script wasn't sourced,
`host_cleanup` also `kill -9`s the invoking shell (`caller_shell_pid`,
forwarded from the top-level guard through `main()`). This closes a real
race: `shutdown` hands off to the init system and returns before the box
actually powers off, and in that gap the still-alive invoking shell — whose
own `HISTFILE` was never touched, since that's `local_cleanup`'s job and it
didn't run — can rewrite its just-deleted `.bash_history` (e.g. via
`PROMPT_COMMAND`, or its own exit-time flush) before the machine halts.
Guarded to never target PID 1, in case the parent turns out to be a
non-shell context (e.g. a systemd unit) with nothing worth killing.

### `get_escalation_command()`

Probes for `sudo` → `doas` → `pkexec` → `su` in that order and prints
whichever is found first, or an empty string. Kept distro-agnostic
deliberately — do not assume `sudo` is present. Returns the bare command
name only; `main()` special-cases `su`'s different invocation syntax (see
below).

### `main()`

1. If `EUID == 0`, calls `host_cleanup "${caller_shell_pid}"` directly.
2. Otherwise resolves an escalation command via `get_escalation_command`,
   dying if none is found. Builds `cleanup_script` from
   `declare -f host_cleanup err die` (all three — `host_cleanup` calls `err`
   and `die`, and none of them exist yet in a freshly spawned `bash -c`
   unless spliced in) plus a trailing `host_cleanup ${caller_shell_pid}` call
   — `caller_shell_pid` is a global set by the sourcing guard at the bottom
   of the file (empty when sourced), not a parameter of `main()` itself.
3. Invokes that script under the escalation tool. `sudo`/`doas`/`pkexec` all
   accept `<tool> bash -c "<script>"` directly. `su` is special-cased to
   `su -s /bin/bash -c "<script>"` — `su -c` takes the whole command as one
   string run through the target user's shell, so appending `bash -c`
   after it (as if it were a plain command prefix like `sudo`) mis-parses;
   `-s /bin/bash` also guards against root's login shell not being bash.
   Either way, a nonzero exit — whether from the escalation tool itself or
   from `host_cleanup` failing inside it — is reported with `die`.

### Sourcing guard (bottom of file)

Replaces the old (broken) "detect sourced, re-exec via source" trick: that
check lived inside `main()`, where `return` always succeeds regardless of
how the script was invoked, so it never actually caught direct execution.
The current check —
```bash
caller_shell_pid=""
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  err "not sourced, ..."
  caller_shell_pid="${PPID}"
else
  local_cleanup
fi
main "$@"
```
sits at top level (required for `return`/`BASH_SOURCE` vs. `$0` comparison
to mean anything), and only gates `local_cleanup` — `main` (and therefore
`host_cleanup`) always runs either way, since host-level cleanup doesn't
depend on being sourced. When not sourced, `${PPID}` here is the invoking
shell's PID, captured *before* any privilege escalation — after `sudo`/`su`
re-exec, `$PPID` would refer to the escalation tool, not the original shell.
It's threaded through `main()` into `host_cleanup`, which kills it at the
very end (see `host_cleanup` above for why).

## Common Pitfalls

- The script **shuts the host down** at the end of `host_cleanup`. This is
  the intended behavior (it's meant to run as the last step before
  capturing an image), not a bug. Don't add a flag to skip it without
  discussing with the user first — silently changing this would break the
  script's one real use case.
- `host_cleanup` runs under `bash -c` with its source (and `err`/`die`)
  spliced in via `declare -f` when escalated. Any variable or *function* it
  needs must be set/declared *inside* it or added to that `declare -f` list
  — nothing from the outer script's scope is visible there. Forgetting to
  add a new helper function to the `declare -f host_cleanup err die` list in
  `main()` fails at runtime with "command not found" only when escalation
  is actually exercised (i.e. not when already root) — easy to miss.
- `rm -rf` over globs like `/tmp/*` is intentional (see the
  `shellcheck disable=SC2086` comments) — do not "fix" these by quoting the
  glob, that would break the expansion.
- There is no `set -e`/`pipefail` (see Bash Scripts) — every command whose
  failure matters is checked explicitly with `|| err "..."` (recoverable,
  cleanup continues) or `|| die "..."` (unrecoverable, e.g. the final
  `shutdown` call). A new cleanup step that skips this check will fail
  silently instead of being reported.
- The `kill -9 "${caller_shell_pid}"` at the end of `host_cleanup` must stay
  *after* `shutdown -fP now`, not before. Killing the invoking shell earlier
  risks a `SIGHUP` propagating to the escalated cleanup process (same
  session/process group on most terminals) and aborting cleanup partway
  through.

## Testing

`test/sys-unconfigure.bats` is a [bats-core](https://github.com/bats-core/bats-core)
suite. Run it with:

```bash
bats test/sys-unconfigure.bats
```

It never runs the real destructive `host_cleanup` against the real system:

- Small standalone functions (`err`, `die`, `get_escalation_command`) are
  sourced directly out of the shipped script with a `sed`-based
  `extract_fn` helper — tests exercise the real source, not a
  reimplementation of it.
- `main()`'s dispatch logic (which escalation tool gets picked, the exact
  `su -s /bin/bash -c` invocation shape, error propagation via `die`) is
  tested with a local `host_cleanup` stub, so its real body never loads.
- A few tests run the real, unmodified script as a subprocess (both
  executed and sourced) with every destructive external command it calls
  (`rm`, `find`, `truncate`, `sed`, `journalctl`, `shutdown`, `sleep`, plus
  a passthrough `sudo`) replaced on `PATH`, to test the sourcing guard and
  the escalation plumbing together end-to-end. `kill` is a bash builtin, so
  `PATH`-based stubbing can't reach it — the executed-directly test instead
  overrides it with a same-named function, exported into a `bash -c`
  wrapper that then `exec`s the real script, so the override survives into
  the escalated `host_cleanup` invocation without touching the test
  runner's own shell.

**Do not run the suite as root.** Two lines in `host_cleanup`
(`: > /etc/machine-id`, `echo ... > /etc/hostname`) are plain shell
redirections that bypass `PATH`-based stubbing entirely; as an unprivileged
user they fail harmlessly with "Permission denied" (verified — see the
tests' comments), but as root they would really overwrite those files. The
two full-script tests skip themselves if `EUID` is 0, but don't rely on
that if you're adding new tests in the same style.

When adding a new top-level function, add its name to the `declare -f` list
in `main()` if it's called from inside `host_cleanup` (see Common
Pitfalls), and consider whether it needs its own extracted-function test,
a stub-based `main()` dispatch test, or is only reachable through the
full-script end-to-end tests.

## Documentation Conventions

This script must stay distro-agnostic in framing as well as in code —
README/AGENTS.md text should talk about "systemd Linux distros," not any
one distro by name, and new cleanup steps should default to being gated
rather than assumed universal. Concrete per-distro notes (e.g. which tools
exist on which distro) are still useful and belong in comments/docs — that's
factual, not framing bias.

## Release Process

Only commit or tag when explicitly asked. There is no build/version-bump
step — `git tag` the script's committed state directly.

Never `git push` (commits or tags) unless explicitly asked.
