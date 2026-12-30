# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/_test_helpers.bash
# @brief Shared assertion, logging, and CLI option helpers for LibSH test suites.

[[ -n "${_LIBSH_TEST_HELPERS_LOADED:-}" ]] && return 0
_LIBSH_TEST_HELPERS_LOADED=1

PASS_COUNT=0
FAIL_COUNT=0
: "${VERBOSE:=0}"

PASS_COUNT=0
FAIL_COUNT=0
: "${VERBOSE:=0}"

if (( ! ${_LIBSH_FAST_TEST:-0} )); then
	set -E
	trap 'builtin printf "  [ABORT]: %s:%d exited with status %d\n" "${BASH_SOURCE[0]}" "$LINENO" "$?" >&2' ERR
fi

# Parse standard test suite flags (-v|--verbose, -h|--help)
test_parse_args() {
	while (( $# > 0 )); do
		case "$1" in
			-v|--verbose)
				VERBOSE=1
				shift
				;;
			-h|--help)
				builtin printf 'Usage: %s [-v|--verbose]\n' "${0##*/}"
				exit 0
				;;
			*)
				builtin printf 'Unknown option: %s\n' "$1" >&2
				exit 1
				;;
		esac
	done
}

test_pass() {
	(( VERBOSE == 0 )) && return 0
	builtin printf '  [PASS]: %s\n' "$1"
	((PASS_COUNT += 1))
}

test_fail() {
	builtin printf '  [FAIL]: %s\n' "$1" >&2
	((FAIL_COUNT += 1))
}

log_verbose() {
	(( VERBOSE )) || return 0
	builtin printf '  [INFO]: %s\n' "$1"
}

log_verbose_output() {
	(( VERBOSE )) || return 0
	local label="$1" text="$2"
	builtin printf '  [OUT]:  %s:\n' "$label"
	if [[ -z "$text" ]]; then
		builtin printf '          <empty>\n'
	else
		builtin printf '%s\n' "$text" | command sed 's/^/          | /'
	fi
}

assert_eq() {
	local desc="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		((PASS_COUNT += 1))
		(( VERBOSE == 0 )) && return 0
		builtin printf '  [PASS]: %s\n' "$desc"
	else
		builtin printf '  [FAIL]: %s\n          expected: %q\n          actual:   %q\n' \
			"$desc" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_ne() {
	local desc="$1" unexpected="$2" actual="$3"
	if [[ "$unexpected" != "$actual" ]]; then
		((PASS_COUNT += 1))
		(( VERBOSE == 0 )) && return 0
		builtin printf '  [PASS]: %s\n' "$desc"
	else
		builtin printf '  [FAIL]: %s\n          unexpected: %q\n' \
			"$desc" "$unexpected" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_contains() {
	local desc="$1" needle="$2" haystack="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		((PASS_COUNT += 1))
		(( VERBOSE == 0 )) && return 0
		builtin printf '  [PASS]: %s\n' "$desc"
	else
		builtin printf '  [FAIL]: %s\n          missing substring: %q\n          actual output:\n%s\n' \
			"$desc" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_not_contains() {
	local desc="$1" needle="$2" haystack="$3"
	if [[ "$haystack" != *"$needle"* ]]; then
		((PASS_COUNT += 1))
		(( VERBOSE == 0 )) && return 0
		builtin printf '  [PASS]: %s\n' "$desc"
	else
		builtin printf '  [FAIL]: %s\n          unexpected substring: %q\n          actual output:\n%s\n' \
			"$desc" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

test_summary() {
	if (( ${_LIBSH_FAST_TEST:-0} )); then
		return 0
	fi
	builtin printf 'Summary: %d passed, %d failed\n\n' "$PASS_COUNT" "$FAIL_COUNT"
	(( FAIL_COUNT == 0 ))
}
