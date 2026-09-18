#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

# Tests exercise the real script, not reimplementations: small functions are
# sourced directly out of it, main() is tested with a host_cleanup stub, and
# a few tests run the real script end-to-end with destructive commands faked
# on PATH.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../sys-unconfigure"
  FAKE_BIN="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${FAKE_BIN}"
  # bats' own `run --separate-stderr` needs mktemp even when PATH is restricted.
  ln -s "$(command -v mktemp)" "${FAKE_BIN}/mktemp"
  # Some tests let a fake escalation tool really exec bash -c, so it must be reachable.
  ln -s "$(command -v bash)" "${FAKE_BIN}/bash"
}

# A stub standing in for the real (destructive) host_cleanup, for testing
# main()'s dispatch logic in isolation. Defined in setup(), not file scope:
# bats runs a .bats file's top-level code once, before any @test.
setup_host_cleanup_stub() {
  host_cleanup() {
    echo "STUB host_cleanup ran (EUID=${EUID})"
    err "err called from inside host_cleanup"
  }
}

# Prints one top-level function's exact source out of the real script, so
# tests exercise the shipped code rather than a copy of it.
extract_fn() {
  sed -n "/^$1() {/,/^}/p" "${SCRIPT}"
}

# Installs an executable fake command onto FAKE_BIN.
fake_cmd() {
  local name="$1" body="$2"
  printf '#!/bin/bash\n%s\n' "${body}" >"${FAKE_BIN}/${name}"
  chmod +x "${FAKE_BIN}/${name}"
}

# ---------------------------------------------------------------- err/die --

@test "err() prints a timestamped message to stderr only" {
  source <(extract_fn err)
  run --separate-stderr err "boom"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [[ "$stderr" =~ ^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{4}\]\ boom$ ]]
}

@test "die() reports via err() and exits 1" {
  source <(extract_fn err)
  source <(extract_fn die)
  run --separate-stderr die "fatal problem"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"fatal problem"* ]]
}

# ------------------------------------------------- get_escalation_command --

@test "get_escalation_command prefers sudo over doas, pkexec, su" {
  source <(extract_fn get_escalation_command)
  fake_cmd sudo "exit 0"
  fake_cmd doas "exit 0"
  fake_cmd pkexec "exit 0"
  fake_cmd su "exit 0"
  PATH="${FAKE_BIN}" run get_escalation_command
  [ "$output" = "sudo" ]
}

@test "get_escalation_command falls back to doas when sudo is absent" {
  source <(extract_fn get_escalation_command)
  fake_cmd doas "exit 0"
  fake_cmd pkexec "exit 0"
  fake_cmd su "exit 0"
  PATH="${FAKE_BIN}" run get_escalation_command
  [ "$output" = "doas" ]
}

@test "get_escalation_command falls back to pkexec when sudo/doas are absent" {
  source <(extract_fn get_escalation_command)
  fake_cmd pkexec "exit 0"
  fake_cmd su "exit 0"
  PATH="${FAKE_BIN}" run get_escalation_command
  [ "$output" = "pkexec" ]
}

@test "get_escalation_command falls back to su when nothing else is available" {
  source <(extract_fn get_escalation_command)
  fake_cmd su "exit 0"
  PATH="${FAKE_BIN}" run get_escalation_command
  [ "$output" = "su" ]
}

@test "get_escalation_command prints nothing when no tool is available" {
  source <(extract_fn get_escalation_command)
  PATH="${FAKE_BIN}" run get_escalation_command
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ------------------------------------------------------------------ main() --

@test "main() dies with no escalation tool available" {
  source <(extract_fn err)
  source <(extract_fn die)
  source <(extract_fn get_escalation_command)
  source <(extract_fn main)
  setup_host_cleanup_stub
  PATH="${FAKE_BIN}" run --separate-stderr main
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"No supported privilege escalation tool found"* ]]
}

@test "main() escalates via sudo and runs host_cleanup, with err/die spliced in" {
  source <(extract_fn err)
  source <(extract_fn die)
  source <(extract_fn get_escalation_command)
  source <(extract_fn main)
  setup_host_cleanup_stub
  fake_cmd sudo 'exec "$@"' # transparent passthrough, like real sudo without the prompt
  PATH="${FAKE_BIN}" run --separate-stderr main
  [ "$status" -eq 0 ]
  [[ "$output" == *"Using 'sudo' to escalate privileges..."* ]]
  [[ "$output" == *"STUB host_cleanup ran"* ]]
  # Regression check: err must be spliced into the escalated bash -c, or
  # this would be "err: command not found" instead.
  [[ "$stderr" == *"err called from inside host_cleanup"* ]]
}

@test "main() reports failure when the escalation tool itself fails" {
  source <(extract_fn err)
  source <(extract_fn die)
  source <(extract_fn get_escalation_command)
  source <(extract_fn main)
  setup_host_cleanup_stub
  fake_cmd sudo "exit 1"
  PATH="${FAKE_BIN}" run --separate-stderr main
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"host_cleanup failed (escalated via sudo)"* ]]
}

@test "main() invokes su as '-s /bin/bash -c <script>', not 'su -c bash -c ...'" {
  source <(extract_fn err)
  source <(extract_fn die)
  source <(extract_fn get_escalation_command)
  setup_host_cleanup_stub
  source <(extract_fn main)
  # Regression test: su -c takes one command string, unlike sudo/doas/pkexec's
  # argv style. Record su's argv instead of running it, to check the shape.
  fake_cmd su 'printf "%s\n" "$#" "$@" > "'"${BATS_TEST_TMPDIR}"'/su.argv"'
  PATH="${FAKE_BIN}" run main
  [ "$status" -eq 0 ]
  argv="${BATS_TEST_TMPDIR}/su.argv"
  [ "$(sed -n '1p' "${argv}")" = "4" ]
  [ "$(sed -n '2p' "${argv}")" = "-s" ]
  [ "$(sed -n '3p' "${argv}")" = "/bin/bash" ]
  [ "$(sed -n '4p' "${argv}")" = "-c" ]
  # Argument 4 is the spliced script itself, spanning multiple lines.
  [[ "$(tail -n +5 "${argv}")" == *"host_cleanup"* ]]
}

@test "main() calls host_cleanup directly when already root" {
  skip "requires EUID 0 (unassignable in-process); this branch is a single 'if (( EUID == 0 ))' reviewed by inspection"
}

# ----------------------------------------------- nullglob regression test --

@test "nullglob prevents a literal unexpanded glob reaching rm, with no new failure" {
  # Mirrors host_cleanup's `shopt -s nullglob; rm -rf ${path}` idiom against
  # a controlled path, since its own hardcoded system paths aren't safe to
  # test against directly.
  run bash -c '
    shopt -s nullglob
    path="'"${BATS_TEST_TMPDIR}"'/definitely-does-not-exist/*"
    rm -rf ${path}
    echo "exit=$?"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "exit=0" ]
}

# ------------------------------------------- full script, sourcing guard --
#
# Runs the real, unmodified script as a subprocess with every destructive
# command it calls replaced on PATH. Must not run as root: `: > /etc/machine-id`
# and `echo ... > /etc/hostname` are plain redirections that bypass PATH
# stubbing entirely and would write the real files (verified harmless as a
# non-root user — see the skip below).

setup_full_script_fakes() {
  fake_cmd sudo 'exec "$@"'
  fake_cmd rm 'echo "RM $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"'
  fake_cmd find "$(cat <<'EOF'
echo "FIND $*" >>"__LOG__"
exit 0
EOF
)"
  fake_cmd truncate 'echo "TRUNCATE $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"'
  fake_cmd sed 'echo "SED $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"'
  fake_cmd journalctl 'echo "JOURNALCTL $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"'
  fake_cmd shutdown 'echo "SHUTDOWN $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"'
  fake_cmd sleep 'exit 0'
  sed -i "s#__LOG__#${BATS_TEST_TMPDIR}/tool.log#" "${FAKE_BIN}/find"
}

@test "executed directly: warns, still cleans and shuts down, then kills the invoking shell" {
  if [ "${EUID}" -eq 0 ]; then
    skip "must not run as root: two host_cleanup lines bypass PATH stubbing and write real system files"
  fi
  setup_full_script_fakes
  # kill is a bash builtin, so PATH stubbing can't intercept it. Override it
  # with a same-named function (functions win over builtins) exported into a
  # wrapper bash -c that then exec's the real script in place — the override
  # survives exec and propagates into the escalated host_cleanup invocation,
  # without leaking into the test runner's own shell, so this test's real
  # PPID can safely be a stand-in for "the invoking shell" instead of
  # actually being SIGKILLed.
  PATH="${FAKE_BIN}:${PATH}" run --separate-stderr bash -c '
    kill() { echo "KILL $*" >>"'"${BATS_TEST_TMPDIR}"'/tool.log"; }
    export -f kill
    exec "'"${SCRIPT}"'"
  '
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"not sourced; this shell will be terminated once cleanup finishes"* ]]
  [[ "$output" == *"Using 'sudo' to escalate privileges..."* ]]
  [[ "$output" == *"Starting system image clean..."* ]]
  [[ "$output" == *"Shutting down now."* ]]
  [[ "$(cat "${BATS_TEST_TMPDIR}/tool.log")" == *"SHUTDOWN -fP now"* ]]
  [[ "$(cat "${BATS_TEST_TMPDIR}/tool.log")" =~ KILL\ -9\ [0-9]+ ]]
}

@test "sourced: clears shell history with no warning, still cleans and shuts down" {
  if [ "${EUID}" -eq 0 ]; then
    skip "must not run as root: two host_cleanup lines bypass PATH stubbing and write real system files"
  fi
  setup_full_script_fakes
  PATH="${FAKE_BIN}:${PATH}" run --separate-stderr bash -c "source '${SCRIPT}'"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"not sourced"* ]]
  [[ "$output" == *"Clearing shell history..."* ]]
  [[ "$output" == *"Shutting down now."* ]]
  [[ "$(cat "${BATS_TEST_TMPDIR}/tool.log")" == *"SHUTDOWN -fP now"* ]]
}
