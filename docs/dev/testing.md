How the bats suite works, and the rules for adding tests.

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
Pitfalls in pitfalls.md), and consider whether it needs its own extracted-function test,
a stub-based `main()` dispatch test, or is only reachable through the
full-script end-to-end tests.
