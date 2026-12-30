#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail
unset LIBSH_HOME LIBSH_PATH LIBSH_DIRTY

_SELF="${BASH_SOURCE[0]}"
[[ -L "$_SELF" ]] && _SELF="$(command readlink -f -- "$_SELF")"
[[ "$_SELF" != */* ]] && _SELF="./$_SELF"
_TESTS_DIR="${_SELF%/*}"
# shellcheck source=/dev/null
. "${_TESTS_DIR}/../libsh.bash"
# shellcheck source=tests/_test_helpers.bash
. "${_TESTS_DIR}/_test_helpers.bash"
unset _SELF _TESTS_DIR

test_parse_args "$@"

EXPECTED_SHELLCHECK_WRAPPER_VERSION="0.1.0"
EXPECTED_GEN_DOCS_VERSION="0.2.0"
EXPECTED_CHECK_LIBSH_VERSION="0.1.0"
EXPECTED_LIBSH_ENV_VERSION="0.6.11"

printf 'Running Test Core CLI test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: `libsh env` prints 4 KEY=VALUE lines matching active runtime variables
# ---------------------------------------------------------------------------
env_out="$(libsh env)"
env_lines="$(printf '%s\n' "$env_out" | wc -l | tr -d ' ')"
assert_eq "1a. libsh env outputs 4 lines" "4" "$env_lines"
assert_contains "1b. libsh env reports LIBSH_VERSION" "LIBSH_VERSION=$LIBSH_VERSION" "$env_out"
assert_contains "1c. libsh env reports LIBSH_HOME" "LIBSH_HOME=$LIBSH_HOME" "$env_out"
assert_contains "1d. libsh env reports LIBSH_PATH" "LIBSH_PATH=$LIBSH_PATH" "$env_out"
assert_contains "1e. libsh env reports LIBSH_DIRTY=0" "LIBSH_DIRTY=0" "$env_out"

# ---------------------------------------------------------------------------
# Test 2: `libsh status` prints runtime summary, library counts, and `libsh-env` hint
# ---------------------------------------------------------------------------
libsh source core/msg
status_out="$(libsh status)"
assert_contains "2a. libsh status shows version" "LIBSH_VERSION:    $LIBSH_VERSION" "$status_out"
assert_contains "2b. libsh status shows LIBSH_HOME" "LIBSH_HOME:       $LIBSH_HOME" "$status_out"
assert_contains "2c. libsh status shows loaded library count" "Loaded libraries: 1" "$status_out"
assert_contains "2d. libsh status includes libsh-env status hint" "libsh-env status" "$status_out"

# ---------------------------------------------------------------------------
# Test 3: `libsh load|unload|init` fails with a helpful `libsh-env` redirect warning
# ---------------------------------------------------------------------------
err_load=""
if err_load="$(libsh load dev 2>&1 >/dev/null)"; then
	test_fail "3a. libsh load should exit non-zero"
else
	assert_contains "3a. libsh load dev prints libsh-env redirect warning" \
		"WARN:  libsh: 'load' is managed by 'libsh-env' (did you mean 'libsh-env load dev'?)" \
		"$err_load"
fi

err_unload=""
if err_unload="$(libsh unload 2>&1 >/dev/null)"; then
	test_fail "3b. libsh unload should exit non-zero"
else
	assert_contains "3b. libsh unload prints libsh-env redirect warning without trailing space" \
		"WARN:  libsh: 'unload' is managed by 'libsh-env' (did you mean 'libsh-env unload'?)" \
		"$err_unload"
fi

# ---------------------------------------------------------------------------
# Test 4: `libsh status <target>` inspects specific libraries, modules, assets & versions
# ---------------------------------------------------------------------------
status_core="$(libsh status libsh)"
assert_contains "4a. libsh status libsh shows loaded state and version" "[loaded    ] v$LIBSH_VERSION" "$status_core"

status_msg="$(libsh status core/msg -d)"
assert_contains "4b. libsh status core/msg -d shows loaded state and @brief" "[loaded    ]" "$status_msg"

status_dir="$(libsh status core -d)"
assert_contains "4c. libsh status core inspects core module directory" "Module core/ v0.1.0 (" "$status_dir"

rc=0
libsh status no/such/module >/dev/null 2>&1 || rc=$?
assert_eq "4d. libsh status exits with code 2 on missing target" "2" "$rc"

# ---------------------------------------------------------------------------
# Test 5: Programmable completions (`etc/libsh.bash-completions`)
# ---------------------------------------------------------------------------
if [[ -r "$LIBSH_HOME/etc/libsh.bash-completions" ]]; then
	# shellcheck source=/dev/null
	. "$LIBSH_HOME/etc/libsh.bash-completions"

	COMP_WORDS=(libsh "")
	COMP_CWORD=1
	__libsh_complete
	comp_top="${COMPREPLY[*]}"
	assert_contains "5a. top-level completion includes doc" "doc" "$comp_top"
	assert_contains "5b. top-level completion includes info" "info" "$comp_top"
	assert_contains "5c. top-level completion includes search" "search" "$comp_top"

	COMP_WORDS=(libsh doc "")
	COMP_CWORD=2
	__libsh_complete
	comp_doc="${COMPREPLY[*]}"
	assert_contains "5d. libsh doc completion includes libsh" "libsh" "$comp_doc"
	assert_contains "5e. libsh doc completion includes core/msg" "core/msg" "$comp_doc"
	assert_contains "5e-asset. libsh doc completion includes audio/fob-bridge.py" "audio/fob-bridge.py" "$comp_doc"

	COMP_WORDS=(libsh status "")
	COMP_CWORD=2
	__libsh_complete
	comp_status="${COMPREPLY[*]}"
	assert_contains "5e-status-lib. libsh status completion includes core/msg" "core/msg" "$comp_status"
	assert_contains "5e-status-asset. libsh status completion includes audio/fob-bridge.py" "audio/fob-bridge.py" "$comp_status"


	COMP_WORDS=(libsh search --)
	COMP_CWORD=2
	__libsh_complete
	comp_srch_flags="${COMPREPLY[*]}"
	assert_contains "5f. libsh search flag completion includes --doc" "--doc" "$comp_srch_flags"
	assert_contains "5g. libsh search flag completion includes --full" "--full" "$comp_srch_flags"

	COMP_WORDS=(bin/check-libsh "-")
	COMP_CWORD=1
	__libsh_check_complete
	comp_chk_top="${COMPREPLY[*]}"
	assert_contains "5h. check-libsh top-level flag completion includes -F" "-F" "$comp_chk_top"
	assert_contains "5i. check-libsh top-level flag completion includes --fast" "--fast" "$comp_chk_top"

	COMP_WORDS=(bin/check-libsh test "-")
	COMP_CWORD=2
	__libsh_check_complete
	comp_chk_test="${COMPREPLY[*]}"
	assert_contains "5j. check-libsh test flag completion includes -F" "-F" "$comp_chk_test"
	assert_contains "5k. check-libsh test flag completion includes --fast" "--fast" "$comp_chk_test"

	COMP_WORDS=(bin/check-libsh test_libsh.bash "-")
	COMP_CWORD=2
	__libsh_check_complete
	comp_chk_auto="${COMPREPLY[*]}"
	assert_contains "5l. check-libsh auto-dispatched test suite flag completion includes --fast" "--fast" "$comp_chk_auto"
fi

# ---------------------------------------------------------------------------
# Test 6: Tiered `libsh -h`, `libsh help`, `libsh help -v`, and `libsh man`
# ---------------------------------------------------------------------------
short_h="$(libsh -h)"
assert_contains "6a. libsh -h prints concise usage banner" "Usage: libsh <" "$short_h"
assert_not_contains "6b. libsh -h omits grouped overview sections" "Loading & Guards:" "$short_h"

help_overview="$(libsh help)"
assert_contains "6c. libsh help prints Loading & Guards group" "Loading & Guards:" "$help_overview"
assert_contains "6d. libsh help prints Discovery & Introspection group" "Discovery & Introspection:" "$help_overview"
assert_not_contains "6e. libsh help omits full manual exit codes table" "EXIT CODES" "$help_overview"

man_full="$(libsh man)"
assert_contains "6f. libsh man prints full manual header" "LIBSH(1)" "$man_full"
assert_contains "6g. libsh man includes TERMINOLOGY section" "TERMINOLOGY" "$man_full"
assert_contains "6h. libsh man includes EXIT CODES section" "EXIT CODES" "$man_full"

man_ls="$(libsh man ls)"
assert_contains "6i. libsh man ls prints list subcommand help" "Usage: libsh list|ls" "$man_ls"

if [[ -r "$LIBSH_HOME/etc/libsh.bash-completions" ]]; then
	COMP_WORDS=(libsh man "")
	COMP_CWORD=2
	__libsh_complete
	comp_man="${COMPREPLY[*]}"
	assert_contains "6j. libsh man completion includes status" "status" "$comp_man"
fi

# ---------------------------------------------------------------------------
# Test 7: `bin/shellcheck`, `bin/gen-docs-libsh`, `bin/check-libsh` and `bin/libsh-env` version reporting
# ---------------------------------------------------------------------------
if command -v shellcheck >/dev/null 2>&1 && [[ -x "$LIBSH_HOME/bin/shellcheck" ]]; then
	sc_wrap_ver="$("$LIBSH_HOME/bin/shellcheck" --wrapper-version)"
	assert_eq "7a. bin/shellcheck --wrapper-version reports ${EXPECTED_SHELLCHECK_WRAPPER_VERSION}" "${EXPECTED_SHELLCHECK_WRAPPER_VERSION}" "$sc_wrap_ver"

	sc_libsh_ver="$(libsh version "./bin/shellcheck")"
	assert_eq "7b. libsh version ./bin/shellcheck matches wrapper version" "$sc_wrap_ver" "$sc_libsh_ver"
fi

if [[ -x "$LIBSH_HOME/bin/gen-docs-libsh" ]]; then
	gd_ver="$("$LIBSH_HOME/bin/gen-docs-libsh" --version)"
	assert_eq "7c. bin/gen-docs-libsh --version reports ${EXPECTED_GEN_DOCS_VERSION}" "${EXPECTED_GEN_DOCS_VERSION}" "$gd_ver"
	assert_eq "7d. bin/gen-docs-libsh version matches --version" "$gd_ver" "$("$LIBSH_HOME/bin/gen-docs-libsh" version)"
	assert_eq "7e. bin/gen-docs-libsh -V matches --version" "$gd_ver" "$("$LIBSH_HOME/bin/gen-docs-libsh" -V)"
	assert_eq "7f. libsh version ./bin/gen-docs-libsh matches" "$gd_ver" "$(libsh version "./bin/gen-docs-libsh")"
fi

if [[ -x "$LIBSH_HOME/bin/check-libsh" ]]; then
	chk_ver="$("$LIBSH_HOME/bin/check-libsh" --version)"
	assert_eq "7g. bin/check-libsh --version reports ${EXPECTED_CHECK_LIBSH_VERSION}" "${EXPECTED_CHECK_LIBSH_VERSION}" "$chk_ver"
	assert_eq "7h. bin/check-libsh version matches --version" "$chk_ver" "$("$LIBSH_HOME/bin/check-libsh" version)"
	assert_eq "7i. bin/check-libsh -V matches --version" "$chk_ver" "$("$LIBSH_HOME/bin/check-libsh" -V)"
	assert_eq "7j. libsh version ./bin/check-libsh matches" "$chk_ver" "$(libsh version "./bin/check-libsh")"
fi

if [[ -r "$LIBSH_HOME/bin/libsh-env" ]]; then
	env_ver="$(bash -c '. "'"$LIBSH_HOME"'/bin/libsh-env" && libsh-env --version')"
	assert_eq "7k. bin/libsh-env --version reports ${EXPECTED_LIBSH_ENV_VERSION}" "${EXPECTED_LIBSH_ENV_VERSION}" "$env_ver"
	assert_eq "7l. bin/libsh-env version matches --version" "$env_ver" "$("$LIBSH_HOME/bin/libsh-env" version)"
	assert_eq "7m. libsh-env --version matches libsh version ./bin/libsh-env" "$(libsh version "./bin/libsh-env")" "$env_ver"
fi

# ---------------------------------------------------------------------------
test_summary
