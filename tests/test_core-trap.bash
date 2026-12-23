#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Locate project root relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
PROJECT_ROOT="$(cd -P "${_SELF%/*}/.." && printf '%s' "$PWD")"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
	local desc="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		printf '  [PASS]: %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL]: %s\n         expected: %q\n         actual:   %q\n' \
			"$desc" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_contains() {
	local desc="$1" needle="$2" haystack="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		printf '  [PASS]: %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL]: %s\n         missing substring: %q\n         actual output:\n%s\n' \
			"$desc" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

# Create isolated temp sandbox and clean up on exit
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/core"
cp "$PROJECT_ROOT/libsh.bash"          "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/trap.bash"  "$SANDBOX/proj/lib/core/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

# Runs snippet in an isolated child bash process, populating RUN_OUT and rc
run_trap() {
	rc=0
	RUN_OUT="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; libsh source core/trap; '"$1" 2>&1)" || rc=$?
}

printf 'Running core/trap test suite...\n'

# Test 1: Multiple callbacks execute in strict LIFO order
run_trap '
	step1() { printf "first\n"; }
	step2() { printf "second\n"; }
	step3() { printf "third\n"; }
	trap_on_exit step1
	trap_on_exit step2
	trap_on_exit step3
	printf "body\n"
'
assert_eq "1. Registered exit handlers run in reverse (LIFO) order" $'body\nthird\nsecond\nfirst' "$RUN_OUT"

# Test 2: Original non-zero exit code is preserved after cleanup stack runs
run_trap '
	cleanup() { printf "cleaned\n"; }
	trap_on_exit cleanup
	exit 42
'
assert_eq "2a. Original non-zero exit code (42) is preserved" "42" "$rc"
assert_eq "2b. Cleanup handler still executes on non-zero exit" "cleaned" "$RUN_OUT"

# Test 3: Failing cleanup callback does not abort earlier callbacks under set -e
run_trap '
	first_cleanup() { printf "first-ran\n"; }
	failing_cleanup() { printf "failing-ran\n"; return 1; }
	trap_on_exit first_cleanup
	trap_on_exit failing_cleanup
'
assert_eq "3a. Exit code 0 is preserved when cleanup callback fails" "0" "$rc"
assert_eq "3b. All callbacks run even when one fails under set -e" $'failing-ran\nfirst-ran' "$RUN_OUT"

# Test 4: SIGTERM triggers EXIT stack and exits with 143
run_trap '
	on_term_cleanup() { printf "term-cleaned\n"; }
	trap_on_exit on_term_cleanup
	kill -TERM "$$"
'
assert_eq "4a. SIGTERM exits with 143" "143" "$rc"
assert_eq "4b. SIGTERM runs the EXIT cleanup stack" "term-cleaned" "$RUN_OUT"

# Test 5: SIGINT triggers EXIT stack and exits with 130
run_trap '
	on_int_cleanup() { printf "int-cleaned\n"; }
	trap_on_exit on_int_cleanup
	kill -INT "$$"
'
assert_eq "5a. SIGINT exits with 130" "130" "$rc"
assert_eq "5b. SIGINT runs the EXIT cleanup stack" "int-cleaned" "$RUN_OUT"

# Test 6: Empty callback argument returns 1 safely
run_trap 'trap_on_exit ""'
assert_eq "6. trap_on_exit rejects empty function name" "1" "$rc"

printf 'Summary: %d passed, %d failed\n\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))

