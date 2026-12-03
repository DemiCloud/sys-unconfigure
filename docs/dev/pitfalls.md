Mistakes that break sys-unconfigure at runtime, with reasons.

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
- There is no `set -e`/`pipefail` (see conventions.md, Bash Scripts) — every command whose
  failure matters is checked explicitly with `|| err "..."` (recoverable,
  cleanup continues) or `|| die "..."` (unrecoverable, e.g. the final
  `shutdown` call). A new cleanup step that skips this check will fail
  silently instead of being reported.
- The `kill -9 "${caller_shell_pid}"` at the end of `host_cleanup` must stay
  *after* `shutdown -fP now`, not before. Killing the invoking shell earlier
  risks a `SIGHUP` propagating to the escalated cleanup process (same
  session/process group on most terminals) and aborting cleanup partway
  through.
