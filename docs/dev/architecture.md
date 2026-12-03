How each function in the sys-unconfigure script works and why.

## Architecture

### `err()` / `die()`

Top-level helpers per the Bash Scripts error-handling rule (docs/dev/conventions.md): `err` writes a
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
see docs/dev/pitfalls.md. No `SIGINT` trap is set, so Ctrl+C during the countdown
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
