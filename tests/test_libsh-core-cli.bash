#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail
unset LIBSH_HOME LIBSH_PATH LIBSH_DIRTY

_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
# shellcheck source=/dev/null
. "${_self%/*}/../libsh.bash" && unset _self

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
	local actual="$1" expected="$2" label="$3"
	if [[ "$actual" == "$expected" ]]; then
		printf '  [PASS]: %s\n' "$label"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL]: %s (expected %q, got %q)\n' "$label" "$expected" "$actual" >&2
		((FAIL_COUNT += 1))
	fi
}

assert_contains() {
	local haystack="$1" needle="$2" label="$3"
	if [[ "$haystack" == *"$needle"* ]]; then
		printf '  [PASS]: %s\n' "$label"
		((PASS_COUNT += 1))
	else
		printf '  [FAIL]: %s (expected substring %q in %q)\n' "$label" "$needle" "$haystack" >&2
		((FAIL_COUNT += 1))
	fi
}

# ---------------------------------------------------------------------------
# 1. `libsh env` prints 4 KEY=VALUE lines matching active runtime variables
# ---------------------------------------------------------------------------
env_out="$(libsh env)"
env_lines="$(printf '%s\n' "$env_out" | wc -l | tr -d ' ')"
assert_eq "$env_lines" "4" "1a. libsh env outputs 4 lines"
assert_contains "$env_out" "LIBSH_VERSION=$LIBSH_VERSION" "1b. libsh env reports LIBSH_VERSION"
assert_contains "$env_out" "LIBSH_HOME=$LIBSH_HOME" "1c. libsh env reports LIBSH_HOME"
assert_contains "$env_out" "LIBSH_PATH=$LIBSH_PATH" "1d. libsh env reports LIBSH_PATH"
assert_contains "$env_out" "LIBSH_DIRTY=0" "1e. libsh env reports LIBSH_DIRTY=0"

# ---------------------------------------------------------------------------
# 2. `libsh status` prints runtime summary, module counts, and `libsh-env` hint
# ---------------------------------------------------------------------------
libsh source core/msg
status_out="$(libsh status)"
assert_contains "$status_out" "LIBSH_VERSION:  $LIBSH_VERSION" "2a. libsh status shows version"
assert_contains "$status_out" "LIBSH_HOME:     $LIBSH_HOME" "2b. libsh status shows LIBSH_HOME"
assert_contains "$status_out" "Loaded modules: 1" "2c. libsh status shows loaded module count"
assert_contains "$status_out" "libsh-env status" "2d. libsh status includes libsh-env status hint"

# ---------------------------------------------------------------------------
# 3. `libsh load|unload|init` fails with a helpful `libsh-env` redirect warning
# ---------------------------------------------------------------------------
err_load=""
if err_load="$(libsh load dev 2>&1 >/dev/null)"; then
	printf '  [FAIL]: 3a. libsh load should exit non-zero\n' >&2
	((FAIL_COUNT += 1))
else
	assert_contains "$err_load" "WARN:  libsh: 'load' is managed by 'libsh-env' (did you mean 'libsh-env load dev'?)" \
		"3a. libsh load dev prints libsh-env redirect warning"
fi

err_unload=""
if err_unload="$(libsh unload 2>&1 >/dev/null)"; then
	printf '  [FAIL]: 3b. libsh unload should exit non-zero\n' >&2
	((FAIL_COUNT += 1))
else
	assert_contains "$err_unload" "WARN:  libsh: 'unload' is managed by 'libsh-env' (did you mean 'libsh-env unload'?)" \
		"3b. libsh unload prints libsh-env redirect warning without trailing space"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf 'Summary: %d passed, %d failed\n\n' "$PASS_COUNT" "$FAIL_COUNT"
(( FAIL_COUNT == 0 ))
