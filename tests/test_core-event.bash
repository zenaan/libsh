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

mkdir -p "$SANDBOX/proj/lib/core"
cp "$PROJECT_ROOT/libsh.bash"          "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"   "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"  "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/event.bash" "$SANDBOX/proj/lib/core/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_event() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source core/event
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running core/event test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: event_mux_open, event_spawn_feeder, event_spawn_tick, event_timer, and event_read
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_event '
	_test_feeder() {
		trap "exit 0" TERM INT
		local out_fd="$1" msg="$2"
		printf "CUSTOM %s\n" "$msg" >&"$out_fd"
		sleep 10
	}
	export -f _test_feeder

	event_mux_open "$1"
	event_spawn_feeder "test:custom" _test_feeder "hello_world"
	event_spawn_tick "test:tick" 0.05 "TICK" "beat"
	event_timer 0.03 "timer_ok"

	got_custom=0 got_tick=0 got_timer=0
	tag="" payload=""
	while (( got_custom == 0 || got_tick == 0 || got_timer == 0 )); do
		event_read tag payload || break
		case "$tag" in
			CUSTOM) [[ "$payload" == "hello_world" ]] && got_custom=1 ;;
			TICK)   [[ "$payload" == "beat" ]] && got_tick=1 ;;
			TIMER)  [[ "$payload" == "timer_ok" ]] && got_timer=1 ;;
		esac
	done

	printf "results=%d,%d,%d\n" "$got_custom" "$got_tick" "$got_timer"
'
assert_eq "1a. Multiplexed loop exits cleanly" "0" "$rc"
assert_eq "1b. Custom feeder, tick, and one-shot timer all deliver expected events" "results=1,1,1" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: event_mux_close reaps background feeder processes and closes FDs
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_event '
	_sleeper_feeder() {
		trap "kill \$(jobs -p) 2>/dev/null || true; exit 0" TERM INT
		read -r _ < <(exec sleep 30) || true
	}
	export -f _sleeper_feeder

	event_mux_open "$1"
	event_spawn_feeder "test:sleeper" _sleeper_feeder
	pid="${_EVENT_FEEDER_PIDS[0]}"
	kill -0 "$pid" && printf "alive=1\n"

	event_mux_close
	sleep 0.05
	if kill -0 "$pid" 2>/dev/null; then
		printf "alive=1\n"
	else
		printf "alive=0\n"
	fi
	printf "fds=%s,%s\n" "${EVENT_MUX_RFD:-closed}" "${EVENT_MUX_WFD:-closed}"
'
assert_eq "2a. event_mux_close terminates feeders and clears FDs" $'alive=1\nalive=0\nfds=closed,closed' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: event_spawn_feeder fails safely when mux is not open
# ---------------------------------------------------------------------------
run_event 'event_spawn_feeder "test:fail" true'
assert_eq "3. event_spawn_feeder returns 1 when EVENT_MUX_WFD is closed" "1" "$rc"

# ---------------------------------------------------------------------------
test_summary
