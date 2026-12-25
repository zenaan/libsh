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

mkdir -p "$SANDBOX/proj/lib/core"
cp "$PROJECT_ROOT/libsh.bash"        "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash" "$SANDBOX/proj/lib/core/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH NO_COLOR FORCE_COLOR MSG_THEME COLORFGBG DEBUG

# Runs snippet in an isolated child bash process, populating RUN_OUT and rc
run_msg() {
	rc=0
	RUN_OUT="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; , source core/msg; '"$1" 2>&1)" || rc=$?
}

printf 'Running core/msg test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: Plain output & 7-char prefix alignment (non-TTY defaults to plain text)
# ---------------------------------------------------------------------------
run_msg '
	msg_error "Failed to open" "/etc/hosts" "for reading"
	msg_warn  "Deprecated flag" "--old" "used"
	msg_info  "Listening on" "0.0.0.0:8080" "now"
	msg_cmd   "rsync" "-avz src/ dst/"
'
expected_align=$'ERROR: Failed to open /etc/hosts for reading\nWARN:  Deprecated flag --old used\nINFO:  Listening on 0.0.0.0:8080 now\nCMD:   rsync -avz src/ dst/'
assert_eq "1. Diagnostic prefixes align at 7 columns with clean token spacing" "$expected_align" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 2: Zero trailing whitespace when optional arguments are omitted
# ---------------------------------------------------------------------------
run_msg '
	msg_error "One"
	msg_warn  "Two"
	msg_info  "Three"
	msg_cmd   "ls"
	msg_usage "Usage:"
	msg_text  "Plain"
'
expected_notrail=$'ERROR: One\nWARN:  Two\nINFO:  Three\nCMD:   ls\nUsage:\nPlain'
assert_eq "2. No trailing whitespace when optional args are omitted" "$expected_notrail" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 3: Stream routing (diagnostics -> stderr, usage & text -> stdout)
# ---------------------------------------------------------------------------
stdout_only="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; , source core/msg;
	msg_error "err-line"
	msg_warn  "warn-line"
	msg_info  "info-line"
	DEBUG=1 msg_debug "debug-line"
	msg_cmd   "cmd-line"
	msg_usage "Usage:" "app" "[opts]"
	msg_text  "text-line"
' 2>/dev/null)"
expected_stdout=$'Usage: app [opts]\ntext-line'
assert_eq "3a. Only msg_usage and msg_text write to stdout" "$expected_stdout" "$stdout_only"

stderr_only="$(bash -c 'set -euo pipefail; . "'"$SANDBOX"'/proj/libsh.bash"; , source core/msg;
	msg_error "err-line"
	msg_warn  "warn-line"
	msg_info  "info-line"
	DEBUG=1 msg_debug "debug-line"
	msg_cmd   "cmd-line"
	msg_usage "Usage:" "app" "[opts]"
	msg_text  "text-line"
' 2>&1 >/dev/null)"
expected_stderr=$'ERROR: err-line\nWARN:  warn-line\nINFO:  info-line\nDEBUG: debug-line\nCMD:   cmd-line'
assert_eq "3b. All diagnostic functions write to stderr" "$expected_stderr" "$stderr_only"

# ---------------------------------------------------------------------------
# Test 4: msg_debug suppression when DEBUG != 1
# ---------------------------------------------------------------------------
run_msg 'msg_debug "hidden"; DEBUG=0 msg_debug "also-hidden"'
assert_eq "4. msg_debug produces no output unless DEBUG=1" "" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 5: msg_error does NOT exit the script
# ---------------------------------------------------------------------------
run_msg 'msg_error "recoverable"; printf "still-running\n"'
assert_eq "5. msg_error logs error without terminating execution" $'ERROR: recoverable\nstill-running' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 6: msg_fatal default exit code (1) and stderr message
# ---------------------------------------------------------------------------
run_msg 'msg_fatal "Unrecoverable failure" "in step 2"; printf "unreachable\n"'
assert_eq "6a. msg_fatal exits with default code 1" "1" "$rc"
assert_eq "6b. msg_fatal prints FATAL prefix and halts execution" "FATAL: Unrecoverable failure in step 2" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 7: msg_fatal custom exit code via -e <code_0_255>
# ---------------------------------------------------------------------------
run_msg 'msg_fatal -e 42 "Bad config" "/etc/app.conf" "line 9"'
assert_eq "7a. msg_fatal -e 42 exits with code 42" "42" "$rc"
assert_eq "7b. msg_fatal -e 42 preserves token formatting" "FATAL: Bad config /etc/app.conf line 9" "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 8: msg_fatal -e with boundary values (0 and 255)
# ---------------------------------------------------------------------------
run_msg 'msg_fatal -e 0 "Clean abort"'
assert_eq "8a. msg_fatal -e 0 allows exit code 0" "0" "$rc"

run_msg 'msg_fatal -e 255 "Max exit code"'
assert_eq "8b. msg_fatal -e 255 allows exit code 255" "255" "$rc"

# ---------------------------------------------------------------------------
# Test 9: msg_fatal invalid -e argument falls back safely to 1 with warning
# ---------------------------------------------------------------------------
run_msg 'msg_fatal -e abc "Fallback test"'
assert_eq "9a. Non-numeric -e falls back to exit code 1" "1" "$rc"
assert_contains "9b. Non-numeric -e emits warning" "WARN:  Invalid exit code for msg_fatal: abc (defaulting to 1)" "$RUN_OUT"
assert_contains "9c. Non-numeric -e still prints FATAL message" "FATAL: Fallback test" "$RUN_OUT"

run_msg 'msg_fatal -e 300 "Out of range test"'
assert_eq "9d. Out-of-range -e (>255) falls back to exit code 1" "1" "$rc"

run_msg 'msg_fatal -e'
assert_eq "9e. Dangling -e flag without args does not crash shift" "1" "$rc"

# ---------------------------------------------------------------------------
# Test 10: FORCE_COLOR=1 enables dark theme ANSI colors even when piped
# ---------------------------------------------------------------------------
FORCE_COLOR=1 run_msg '
	msg_info "Starting" "service" "now"
	msg_warn "Low" "disk"
	msg_usage "Usage:" "tool"
'
assert_contains "10a. Dark theme uses green (32m) for msg_info" $'INFO:  Starting \033[32mservice\033[0m now' "$RUN_OUT"
assert_contains "10b. Dark theme uses yellow (33m) for msg_warn" $'\033[33mWARN:\033[0m  Low \033[33mdisk\033[0m' "$RUN_OUT"
assert_contains "10c. Dark theme uses green (32m) for msg_usage" $'Usage: \033[32mtool\033[0m' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 11: NO_COLOR takes precedence over non-TTY / default, FORCE_COLOR=1 overrides NO_COLOR
# ---------------------------------------------------------------------------
NO_COLOR=1 run_msg 'msg_error "Plain"'
assert_eq "11a. NO_COLOR=1 suppresses ANSI escapes" "ERROR: Plain" "$RUN_OUT"

NO_COLOR=1 FORCE_COLOR=1 run_msg 'msg_info "Forced" "color"'
assert_contains "11b. FORCE_COLOR=1 overrides NO_COLOR=1" $'\033[32mcolor\033[0m' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 12: Explicit MSG_THEME=light switches to high-contrast light-background palette
# ---------------------------------------------------------------------------
FORCE_COLOR=1 MSG_THEME=light run_msg '
	msg_info "Starting" "service"
	msg_warn "Low" "disk"
	msg_usage "Usage:" "tool"
'
assert_contains "12a. Light theme uses blue (34m) for msg_info" $'INFO:  Starting \033[34mservice\033[0m' "$RUN_OUT"
assert_contains "12b. Light theme uses magenta (35m) for msg_warn" $'\033[35mWARN:\033[0m  Low \033[35mdisk\033[0m' "$RUN_OUT"
assert_contains "12c. Light theme uses blue (34m) for msg_usage" $'Usage: \033[34mtool\033[0m' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 13: COLORFGBG fallback detects light background ("0;15") when MSG_THEME is unset
# ---------------------------------------------------------------------------
FORCE_COLOR=1 COLORFGBG="0;15" run_msg 'msg_info "Auto" "light"'
assert_contains "13a. COLORFGBG=0;15 selects light theme automatically" $'INFO:  Auto \033[34mlight\033[0m' "$RUN_OUT"

FORCE_COLOR=1 COLORFGBG="0;15" MSG_THEME=dark run_msg 'msg_info "Explicit" "dark"'
assert_contains "13b. Explicit MSG_THEME=dark overrides COLORFGBG=0;15" $'INFO:  Explicit \033[32mdark\033[0m' "$RUN_OUT"

# ---------------------------------------------------------------------------
# Test 14: Clean namespace (_MSG_THEME unset after load, readonly constants protected)
# ---------------------------------------------------------------------------
run_msg '
	if [[ -v _MSG_THEME ]]; then
		printf "leaked\n"
	else
		printf "clean\n"
	fi
'
assert_eq "14. _MSG_THEME is unset after module initialization" "clean" "$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
