#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Locate project root relative to this test script
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
_TESTS_DIR="${_self%/*}"
_PROJECT_DIR="${_TESTS_DIR}/.."
[[ "$_PROJECT_DIR" == -* ]] && _PROJECT_DIR="./$_PROJECT_DIR"
PROJECT_ROOT="$(unset CDPATH; builtin cd -P "$_PROJECT_DIR" >/dev/null 2>&1 && builtin printf '%s' "$PWD")"
# shellcheck source=tests/_test_helpers.bash
. "$_TESTS_DIR/_test_helpers.bash"
unset _self _TESTS_DIR _PROJECT_DIR

test_parse_args "$@"

SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/sys" "$SANDBOX/proj/etc/templates" "$SANDBOX/bin" "$SANDBOX/run"
cp "$PROJECT_ROOT/libsh.bash"                                         "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"                                  "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"                                 "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/lock.bash"                                 "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/event.bash"                                "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/sys/power.bash"                                 "$SANDBOX/proj/lib/sys/"
cp "$PROJECT_ROOT/etc/templates/suspend-aware-daemon-template.bash"   "$SANDBOX/proj/etc/templates/"
chmod +x "$SANDBOX/proj/etc/templates/suspend-aware-daemon-template.bash"

# Mock gdbus and systemd-inhibit so suspend/resume cycle runs deterministically without root
cat > "$SANDBOX/bin/gdbus" <<'EOF'
#!/usr/bin/env bash
sleep 0.1
printf '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (true,)\n'
sleep 0.1
printf '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (false,)\n'
sleep 10
EOF
chmod +x "$SANDBOX/bin/gdbus"

cat > "$SANDBOX/bin/systemd-inhibit" <<'EOF'
#!/usr/bin/env bash
while (( $# > 0 )); do
	case "$1" in
		--*=*) shift ;;
		--*)   shift 2 ;;
		*)     break ;;
	esac
done
exec "$@"
EOF
chmod +x "$SANDBOX/bin/systemd-inhibit"

TPL="$SANDBOX/proj/etc/templates/suspend-aware-daemon-template.bash"
export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

printf 'Running suspend-aware-daemon-template test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: version and help subcommands
# ---------------------------------------------------------------------------
ver_out="$(XDG_RUNTIME_DIR="$SANDBOX/run" "$TPL" version)"
assert_eq "1a. Template 'version' subcommand outputs 0.1.0" "0.1.0" "$ver_out"

help_out="$(XDG_RUNTIME_DIR="$SANDBOX/run" "$TPL" --help)"
assert_contains "1b. Template '--help' displays usage banner" "Usage:" "$help_out"

# ---------------------------------------------------------------------------
# Test 2: Full daemon lifecycle (startup, ping, suspend/resume, --replace, quit & FIFO cleanup)
# ---------------------------------------------------------------------------
daemon_log="$SANDBOX/daemon.log"
state_dir="$SANDBOX/run/${USER:-$(id -un)}-suspend-aware-daemon-template.bash"
cmd_fifo="${state_dir}/cmd.fifo"

PATH="$SANDBOX/bin:$PATH" XDG_RUNTIME_DIR="$SANDBOX/run" TICK_INTERVAL=1 "$TPL" >"$daemon_log" 2>&1 &
daemon_pid=$!

for _ in {1..40}; do
	[[ -p "$cmd_fifo" ]] && break
	sleep 0.05
done
[[ -p "$cmd_fifo" ]] || {
	kill "$daemon_pid" 2>/dev/null || true
	assert_eq "2a. Template creates cmd.fifo on startup (log: $(<"$daemon_log"))" "exists" "missing"
	test_summary
	exit 1
}

printf 'ping hello_daemon\n' > "$cmd_fifo"

# Wait briefly for ping and mock gdbus suspend/resume events to be logged
for _ in {1..40}; do
	log_txt="$(<"$daemon_log")"
	if [[ "$log_txt" == *"PONG hello_daemon"* && "$log_txt" == *"System suspending:"* && "$log_txt" == *"System resumed:"* ]]; then
		break
	fi
	sleep 0.05
done

log_txt="$(<"$daemon_log")"
assert_contains "2b. Template handles CMD ping" "PONG hello_daemon" "$log_txt"
assert_contains "2c. Template handles POWER SUSPEND" "System suspending:" "$log_txt"
assert_contains "2d. Template handles POWER RESUME" "System resumed:" "$log_txt"

# Send quit command and verify clean exit + FIFO removal
printf 'quit\n' > "$cmd_fifo"
rc=0
wait "$daemon_pid" || rc=$?
assert_eq "2e. Template exits cleanly (status 0) on quit" "0" "$rc"
[[ ! -e "$cmd_fifo" ]] && fifo_gone=1 || fifo_gone=0
assert_eq "2f. Template removes cmd.fifo on exit" "1" "$fifo_gone"

# ---------------------------------------------------------------------------
test_summary
