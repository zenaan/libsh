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

mkdir -p "$SANDBOX/proj/lib/core"
cp "$PROJECT_ROOT/libsh.bash"          "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"   "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"  "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/lock.bash"  "$SANDBOX/proj/lib/core/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_lock() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source core/lock
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running core/lock test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: lock_acquire writes PID, blocks concurrent non-replace caller, and releases cleanly
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_lock '
	lf="$1/test1.lock"
	lock_acquire "$lf" 0
	[[ -n "$LIBSH_LOCK_FD" ]] && printf "fd_open=1\n"
	pid_in_file="$(<"$lf")"
	[[ "$pid_in_file" == "$$" ]] && printf "pid_match=1\n"

	# Second process without --replace must fail
	if bash -c '\''set -euo pipefail; . "$1/proj/libsh.bash"; libsh source core/lock; lock_acquire "$2" 0'\'' _ "$1" "$lf" >/dev/null 2>&1; then
		printf "second_blocked=0\n"
	else
		printf "second_blocked=1\n"
	fi

	lock_release
	[[ -z "$LIBSH_LOCK_FD" ]] && printf "fd_closed=1\n"
'
assert_eq "1. lock_acquire acquires exclusive lock, records PID, blocks duplicate, and releases cleanly" \
	$'fd_open=1\npid_match=1\nsecond_blocked=1\nfd_closed=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: --replace handoff via control FIFO command
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_lock '
	lf="$1/test2.lock"
	fifo="$1/test2.fifo"
	mkfifo -m 600 "$fifo"

	# Start holder process that exits cleanly upon reading "quit" from FIFO
	bash -c '\''
		set -euo pipefail
		. "$1/proj/libsh.bash"
		libsh source core/lock
		lock_acquire "$2" 0
		read -r cmd < "$3"
		[[ "$cmd" == "quit" ]] && exit 0
	'\'' _ "$1" "$lf" "$fifo" &
	holder_pid=$!

	# Wait briefly until holder acquires lock
	for _ in {1..20}; do
		[[ -s "$lf" ]] && break
		sleep 0.02
	done

	lock_acquire "$lf" 1 "$fifo" "quit"
	wait "$holder_pid" || true
	printf "replaced_via_fifo=1\n"
'
assert_eq "2. lock_acquire with replace=1 signals holder via FIFO and takes over lock" \
	"replaced_via_fifo=1" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: --replace handoff via PID SIGTERM fallback (when no FIFO is provided)
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_lock '
	lf="$1/test3.lock"

	bash -c '\''
		set -euo pipefail
		. "$1/proj/libsh.bash"
		libsh source core/lock
		lock_acquire "$2" 0
		read -r _ < <(exec sleep 10) || true
	'\'' _ "$1" "$lf" &
	holder_pid=$!

	for _ in {1..20}; do
		[[ -s "$lf" ]] && break
		sleep 0.02
	done

	lock_acquire "$lf" 1
	wait "$holder_pid" 2>/dev/null || true
	printf "replaced_via_sigterm=1\n"
'
assert_eq "3. lock_acquire with replace=1 falls back to SIGTERM via lock PID when no FIFO is given" \
	"replaced_via_sigterm=1" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 4: lock_close_inherited closes LIBSH_LOCK_FD in child subshells without unlocking parent
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_lock '
	lf="$1/test4.lock"
	lock_acquire "$lf" 0
	(
		lock_close_inherited
		[[ -z "$LIBSH_LOCK_FD" ]] && printf "child_closed=1\n"
	)
	# Parent still holds exclusive lock
	if flock -n "$lf" true 2>/dev/null; then
		printf "parent_still_locked=0\n"
	else
		printf "parent_still_locked=1\n"
	fi
'
assert_eq "4. lock_close_inherited closes FD in child while parent retains exclusive lock" \
	$'child_closed=1\nparent_still_locked=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 5: Missing lock_file argument returns 1
# ---------------------------------------------------------------------------
run_lock 'lock_acquire ""'
assert_eq "5. lock_acquire rejects empty lock_file" "1" "$rc"

# ---------------------------------------------------------------------------
test_summary
