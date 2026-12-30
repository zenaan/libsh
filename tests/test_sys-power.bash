#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Locate project root relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(command readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
_TESTS_DIR="${_SELF%/*}"
_PROJECT_DIR="${_TESTS_DIR}/.."
[[ "$_PROJECT_DIR" == -* ]] && _PROJECT_DIR="./$_PROJECT_DIR"
PROJECT_ROOT="$(unset CDPATH; builtin cd -P "$_PROJECT_DIR" >/dev/null 2>&1 && builtin printf '%s' "$PWD")"
# shellcheck source=tests/_test_helpers.bash
. "$_TESTS_DIR/_test_helpers.bash"
unset _SELF _TESTS_DIR _PROJECT_DIR

test_parse_args "$@"

SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/sys" "$SANDBOX/bin"
cp "$PROJECT_ROOT/libsh.bash"          "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"   "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"  "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/event.bash" "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/sys/power.bash"  "$SANDBOX/proj/lib/sys/"

# Mock gdbus monitor & systemd-inhibit for deterministic suspend/resume testing
cat > "$SANDBOX/bin/gdbus" <<'EOF'
#!/usr/bin/env bash
printf '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (true,)\n'
sleep 0.1
printf '/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (false,)\n'
sleep 5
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

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_power() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source core/event sys/power
EOF
		printf '%s\n' "$1"
	} | PATH="$SANDBOX/bin:$PATH" bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running sys/power test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Full suspend -> power_suspend_ack -> resume cycle & FIFO cleanup
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_power '
	ack_file="$1/power.ack"
	event_mux_open "'"$SANDBOX"'"
	power_watch_start "$EVENT_MUX_WFD" "test:power" "Unit test" 5 "$ack_file"

	tag="" payload=""
	event_read tag payload
	printf "ev1=%s:%s\n" "$tag" "$payload"
	power_suspend_ack

	event_read tag payload
	printf "ev2=%s:%s\n" "$tag" "$payload"

	power_watch_stop
	[[ ! -e "$ack_file" ]] && printf "fifo_removed=1\n"
'
assert_eq "1. Suspend and resume signals flow cleanly and power_watch_stop removes ACK FIFO" \
	$'ev1=POWER:SUSPEND\nev2=POWER:RESUME\nfifo_removed=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: Missing out_fd returns 1
# ---------------------------------------------------------------------------
run_power 'power_watch_start ""'
assert_eq "2. power_watch_start rejects empty out_fd" "1" "$rc"

# ---------------------------------------------------------------------------
test_summary
