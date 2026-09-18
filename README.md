# sys-unconfigure

A single-file Bash script that strips host-identity and history state from a
Linux system so it can be captured as a clean VM, container, or cloud image
template — on any distro running systemd, not just one in particular.

It clears shell/tool history, SSH host keys, the machine ID, network leases,
logs, and assorted daemon state, then shuts the host down so it's ready to be
imaged. Distro-specific steps (e.g. `transactional-update`, `rpm-ostree`
state) only run if that tool's state directory actually exists, so the same
script is safe to run unmodified across distros.

## Requirements

- Bash 4+
- systemd (uses `journalctl` and various `/var/lib/systemd` paths)
- Root, or one of `sudo` / `doas` / `pkexec` / `su` for privilege escalation

## Usage

```bash
sudo ./sys-unconfigure
```

Or, without root, let it escalate itself:

```bash
./sys-unconfigure
```

The script:

1. Clears the *invoking* shell's history first, so the command that ran it
   never ends up in a history file.
2. Escalates to root if needed (`sudo`, `doas`, `pkexec`, or `su`, in that
   order — whichever is found first).
3. Cleans the host (see below), then **shuts it down**.

There is no dry-run mode. This is meant to be the last thing you run before
capturing/imaging a host — review what it removes (below) before pointing it
at anything you care about.

## What it removes

| Category | Details |
|---|---|
| Shell/tool history | `.bash_history`, `.viminfo`, `.nmcli-history` for root and every user under `/home` |
| Host identity | Machine ID, SSH host keys, hostname (reset to `localhost`), `resolv.conf`, the dynamic `127.0.1.1` hosts entry |
| Network state | systemd-networkd config, DHCP lease files |
| Logs | `/var/log/*` truncated in place, systemd journal rotated and vacuumed |
| Daemon state | Chrony drift/RTC files, systemd timesync clock, systemd random-seed, coredumps, linger state, catalog database, `machine-info` |
| Distro-specific (no-op elsewhere) | YaST logs (openSUSE), `transactional-update` state (openSUSE MicroOS/Aeon), `rpm-ostree` state (Fedora Silverblue/CoreOS), systemd-boot random seed and boot entries, all snapper snapshots across every configured snapper config (if `snapper` is installed) |

## Why it shuts the host down

The intended workflow is: finish configuring a VM/template, run this script
as the very last step, and let it power the host off. You then snapshot or
export the now-powered-off disk as your golden image. Running it any other
time (e.g. on a host you intend to keep using) will still leave it clean,
but also **off** — that's by design, not a bug.

## License

MIT — see [LICENSE](LICENSE).
