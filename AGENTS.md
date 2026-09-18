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
AGENTS.md         This file
README.md         User-facing docs
LICENSE           MIT
scratch/          Throwaway files and notes (gitignored)
```

The script requires no external files at runtime and has no build step —
it's deployed by copying the one file.

## Language and Runtime

- **Bash 4+** (uses arrays and `[[ ]]`). Shebang: `#!/usr/bin/env bash`.
- `set -euo pipefail` at the top — preserve this. Any new command that's
  allowed to fail must be guarded explicitly (`|| true`, an `if`, etc.),
  not left to rely on lax error handling.
- No external dependencies beyond coreutils, `systemd`/`journalctl`, and
  whatever privilege-escalation tool is already on the host.

## Code Style

- 2-space indentation, no tabs.
- Functions declared `name() { ... }`, locals declared with `local`.
- Quote all variable expansions except where a glob must expand
  (`# shellcheck disable=SC2086` marks the intentional cases — keep the
  comment attached to the line it explains).
- Pass [ShellCheck](https://www.shellcheck.net/) with no unexplained
  warnings before committing.

## Architecture

### `local_cleanup()`

Clears the *invoking* shell's in-memory and on-disk history before any
privilege escalation happens, so the command used to launch the script never
lingers in a history file. Runs unconditionally, before `host_cleanup`.

### `host_cleanup()`

The actual image-cleaning logic. Defines a local `log()` helper that
switches format depending on `PPID`: plain output when re-exec'd as PID 1's
child (init-like context), timestamped output otherwise. Everything it
removes:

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

Ends by counting down and calling `shutdown -fP now` — this is
intentional and not a bug to "fix" with a flag; see Common Pitfalls.

### `get_escalation_command()`

Probes for `sudo` → `doas` → `pkexec` → `su -c` in that order and prints
whichever is found first, or an empty string. Kept distro-agnostic
deliberately — do not assume `sudo` is present.

### `main()`

1. Detects whether the script is being executed vs. sourced, and re-execs
   itself via `source` if not, so `local_cleanup`'s `history -c`/`history -w`
   act on the caller's actual shell rather than a subshell.
2. Runs `local_cleanup` unconditionally.
3. If already root, calls `host_cleanup` directly. Otherwise resolves an
   escalation command and re-invokes `host_cleanup` under it by passing the
   function's own source (`declare -f host_cleanup`) into `bash -c` —
   this avoids needing a separate root-only script file.

## Common Pitfalls

- The script **shuts the host down** at the end of `host_cleanup`. This is
  the intended behavior (it's meant to run as the last step before
  capturing an image), not a bug. Don't add a flag to skip it without
  discussing with the user first — silently changing this would break the
  script's one real use case.
- `host_cleanup` runs under `bash -c` with its source spliced in via
  `declare -f` when escalated. Any variable it needs must be set *inside*
  the function (or passed explicitly) — variables from the outer script's
  scope will not be visible there.
- `rm -rf` over globs like `/tmp/*` is intentional (see the
  `shellcheck disable=SC2086` comments) — do not "fix" these by quoting the
  glob, that would break the expansion.
- Because `set -euo pipefail` is active, any new external command that can
  legitimately fail (e.g. a tool that isn't installed) needs its own
  `|| true` or existence check — an unguarded failure aborts the whole
  cleanup partway through.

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
