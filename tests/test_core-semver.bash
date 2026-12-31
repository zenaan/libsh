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
cp "$PROJECT_ROOT/libsh.bash"           "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/semver.bash" "$SANDBOX/proj/lib/core/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_semver() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source core/semver
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running core/semver test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: semver_is_valid accepts dotted versions, v-prefix, and pre-release/build tags
# ---------------------------------------------------------------------------
run_semver '
	semver_is_valid "0.4.11" && printf "ok1=1\n"
	semver_is_valid "v1.2.3-rc.1+build.7" && printf "ok2=1\n"
	semver_is_valid "" || printf "bad1=1\n"
	semver_is_valid "abc" || printf "bad2=1\n"
'
assert_eq "1a. semver_is_valid exits 0" "0" "$rc"
assert_eq "1b. semver_is_valid validates version formats accurately" \
	$'ok1=1\nok2=1\nbad1=1\nbad2=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: semver_eq, semver_lt, semver_le, semver_gt, semver_ge
# ---------------------------------------------------------------------------
run_semver '
	semver_eq "0.4.11" "v0.4.11" && printf "eq=1\n"
	semver_lt "0.4.9" "0.4.11"   && printf "lt=1\n"
	semver_le "0.4.11" "0.4.11"  && printf "le=1\n"
	semver_gt "0.5.0" "0.4.99"   && printf "gt=1\n"
	semver_ge "1.0.0" "v1.0.0"  && printf "ge=1\n"
	semver_lt "0.4.11" "0.4.9"   || printf "not_lt=1\n"
'
assert_eq "2a. Version predicates exit 0" "0" "$rc"
assert_eq "2b. Version comparison predicates handle multi-digit segments and v-prefixes" \
	$'eq=1\nlt=1\nle=1\ngt=1\nge=1\nnot_lt=1' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: semver_cmp populates -1, 0, and 1 via nameref
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_semver '
	c1=99 c2=99 c3=99
	semver_cmp c1 "0.1.0" "0.2.0"
	semver_cmp c2 "0.2.0" "v0.2.0"
	semver_cmp c3 "1.0.0" "0.9.9"
	printf "%d,%d,%d\n" "$c1" "$c2" "$c3"
'
assert_eq "3a. semver_cmp exits 0" "0" "$rc"
assert_eq "3b. semver_cmp returns -1, 0, and 1 via nameref" "-1,0,1" "$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
