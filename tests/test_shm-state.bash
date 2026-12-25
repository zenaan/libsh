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

# ---------------------------------------------------------------------------
# Test 1: shm_state_get creates missing state file if needed
# ---------------------------------------------------------------------------
STATE_A="$SANDBOX/state/vol.state"
F="$STATE_A" run_state <<'EOF'
	shm_state_get cur_vol "$F" "0.75"
	printf 'VAR=%s FILE=%s\n' "$cur_vol" "$(< "$F")"
EOF
assert_eq "1. shm_state_get creates missing state file with default value" "VAR=0.75 FILE=0.75" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: shm_state_get reads existing non-empty state without overwriting it
# ---------------------------------------------------------------------------
F="$STATE_A" run_state <<'EOF'
	shm_state_get cur_vol "$F" "1.0"
	printf 'VAR=%s\n' "$cur_vol"
EOF
assert_eq "2. shm_state_get preserves existing state over default" "VAR=0.75" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: shm_state_get re-initializes empty (0-byte) state file with default
# ---------------------------------------------------------------------------
STATE_EMPTY="$SANDBOX/state/empty.state"
: > "$STATE_EMPTY"
F="$STATE_EMPTY" run_state <<'EOF'
	shm_state_get mode "$F" "muted"
	printf 'VAR=%s FILE=%s\n' "$mode" "$(< "$F")"
EOF
assert_eq "3. shm_state_get re-initializes 0-byte file with default" "VAR=muted FILE=muted" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 4: shm_state_set updates value atomically and leaves no leftover .tmp files
# ---------------------------------------------------------------------------
F="$STATE_A" run_state <<'EOF'
	shm_state_set "$F" "0.42"
	shm_state_get updated "$F" "0.0"
	printf 'UPDATED=%s\n' "$updated"
EOF
assert_eq "4a. shm_state_set overwrites state cleanly" "UPDATED=0.42" "$RUN_OUT"

leftover_tmps="$(find "$SANDBOX/state" -name '*.tmp.*' -print)"
assert_eq "4b. shm_state_set leaves no leftover temporary files" "" "$leftover_tmps"

# ---------------------------------------------------------------------------
# Test 5: shm_state_set allows empty string values
# ---------------------------------------------------------------------------
F="$STATE_A" run_state <<'EOF'
	shm_state_set "$F" ""
	shm_state_get fallback "$F" "default-val"
	printf 'FALLBACK=%s\n' "$fallback"
EOF
assert_eq "5. shm_state_set writes empty value and shm_state_get falls back cleanly" "FALLBACK=default-val" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 6: Argument validation errors return 1 without exiting
# ---------------------------------------------------------------------------
run_state <<'EOF'
	shm_state_get
EOF
assert_eq "6a. shm_state_get with missing args returns 1" "1" "$rc"
assert_contains "6b. shm_state_get logs usage error" "ERROR: shm/state shm_state_get(): expected <STATE_VAR> <STATE_FILE> <DEFAULT>." "$RUN_OUT"

run_state <<'EOF'
	shm_state_set
EOF
assert_eq "6c. shm_state_set with missing args returns 1" "1" "$rc"
assert_contains "6d. shm_state_set logs usage error" "ERROR: shm/state shm_state_set(): expected <STATE_FILE> <VALUE>." "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 7: Unwritable destination triggers msg_fatal -e 91
# ---------------------------------------------------------------------------
UNWRITABLE_PATH="$SANDBOX/nonexistent_dir/locked.state"
F="$UNWRITABLE_PATH" run_state <<'EOF'
	shm_state_set "$F" "1.0"
	printf 'unreachable\n'
EOF
assert_eq "7a. shm_state_set exits with code 91 on write failure" "91" "$rc"
assert_contains "7b. shm_state_set emits FATAL message on write failure" "FATAL: shm/state shm_state_set(): could not write state '1.0' to '$UNWRITABLE_PATH'." "$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
