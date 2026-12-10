#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Locate project root relative to this test script
_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
PROJECT_ROOT="$(cd -P -- "${_SELF%/*}/.." && printf '%s' "$PWD")"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
	local desc="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		printf '  [PASS] %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL] %s\n         expected: %q\n         actual:   %q\n' \
			"$desc" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_contains() {
	local desc="$1" needle="$2" haystack="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		printf '  [PASS] %s\n' "$desc"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL] %s\n         missing substring: %q\n         actual output:\n%s\n' \
			"$desc" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

# Create isolated temp sandbox and clean up on exit
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/shm" "$SANDBOX/state"
cp "$PROJECT_ROOT/libsh.bash"          "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"   "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/shm/state.bash"  "$SANDBOX/proj/lib/shm/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH NO_COLOR FORCE_COLOR MSG_THEME COLORFGBG DEBUG

# Runs snippet in an isolated child bash process, populating RUN_OUT and rc
run_state() {
	rc=0
	RUN_OUT="$(
		{
			printf 'set -euo pipefail\n. "%s/proj/libsh.bash"\nlibsh source shm/state\n' "$SANDBOX"
			cat
		} | bash -s 2>&1
	)" || rc=$?
}

printf 'Running shm/state test suite...\n'

STATE_A="$SANDBOX/state/vol.state"
F="$STATE_A" run_state <<'EOF'
	state_get cur_vol "$F" "0.75"
	printf 'VAR=%s FILE=%s\n' "$cur_vol" "$(< "$F")"
EOF
assert_eq "1. state_get creates missing state file with default value" "VAR=0.75 FILE=0.75" "$RUN_OUT"

# Test 2: state_get reads existing non-empty state without overwriting it
F="$STATE_A" run_state <<'EOF'
	state_get cur_vol "$F" "1.0"
	printf 'VAR=%s\n' "$cur_vol"
EOF
assert_eq "2. state_get preserves existing state over default" "VAR=0.75" "$RUN_OUT"

# Test 3: state_get re-initializes empty (0-byte) state file with default
STATE_EMPTY="$SANDBOX/state/empty.state"
: > "$STATE_EMPTY"
F="$STATE_EMPTY" run_state <<'EOF'
	state_get mode "$F" "muted"
	printf 'VAR=%s FILE=%s\n' "$mode" "$(< "$F")"
EOF
assert_eq "3. state_get re-initializes 0-byte file with default" "VAR=muted FILE=muted" "$RUN_OUT"

# Test 4: state_set updates value atomically and leaves no leftover .tmp files
F="$STATE_A" run_state <<'EOF'
	state_set "$F" "0.42"
	state_get updated "$F" "0.0"
	printf 'UPDATED=%s\n' "$updated"
EOF
assert_eq "4a. state_set overwrites state cleanly" "UPDATED=0.42" "$RUN_OUT"

leftover_tmps="$(find "$SANDBOX/state" -name '*.tmp.*' -print)"
assert_eq "4b. state_set leaves no leftover temporary files" "" "$leftover_tmps"

# Test 5: state_set allows empty string values
F="$STATE_A" run_state <<'EOF'
	state_set "$F" ""
	state_get fallback "$F" "default-val"
	printf 'FALLBACK=%s\n' "$fallback"
EOF
assert_eq "5. state_set writes empty value and state_get falls back cleanly" "FALLBACK=default-val" "$RUN_OUT"

# Test 6: Argument validation errors return 1 without exiting
run_state <<'EOF'
	state_get
EOF
assert_eq "6a. state_get with missing args returns 1" "1" "$rc"
assert_contains "6b. state_get logs usage error" "ERROR: shm/state state_get(): expected <STATE_VAR> <STATE_FILE> <DEFAULT>." "$RUN_OUT"

F="$STATE_A" run_state <<'EOF'
	state_get _state_out "$F" "1.0"
EOF
assert_eq "6c. state_get rejects colliding nameref name (_state_out)" "1" "$rc"

run_state <<'EOF'
	state_set
EOF
assert_eq "6d. state_set with missing args returns 1" "1" "$rc"
assert_contains "6e. state_set logs usage error" "ERROR: shm/state state_set(): expected <STATE_FILE> <VALUE>." "$RUN_OUT"

# Test 7: Unwritable destination triggers msg_fatal -e 91
UNWRITABLE_PATH="$SANDBOX/nonexistent_dir/locked.state"
F="$UNWRITABLE_PATH" run_state <<'EOF'
	state_set "$F" "1.0"
	printf 'unreachable\n'
EOF
assert_eq "7a. state_set exits with code 91 on write failure" "91" "$rc"
assert_contains "7b. state_set emits FATAL message on write failure" "FATAL: shm/state state_set(): could not write state '1.0' to '$UNWRITABLE_PATH'." "$RUN_OUT"

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))

