#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

set -euo pipefail

# Bootstrap libsh relative to this script
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
TESTS_DIR="$(cd -P -- "${_self%/*}" && printf '%s' "$PWD")"

# shellcheck source=../libsh.bash
. "${TESTS_DIR}/../libsh.bash" && unset _self

libsh source core/msg

run_shellcheck() {
	if ! command -v shellcheck >/dev/null 2>&1; then
		msg_warn "shellcheck not installed" "skipping static lint step"
		return 0
	fi

	# Canonicalise targets so -path '*/bin/*', '*/tests/*', '*/etc/*' always match
	local -a scan_targets=()
	local raw="" resolved=""
	if (( $# == 0 )); then
		scan_targets=("$LIBSH_HOME")
	else
		for raw in "$@"; do
			resolved="$(readlink -f -- "$raw")" || msg_fatal "Path not found:" "$raw"
			scan_targets+=("$resolved")
		done
	fi

	local -a files=()
	mapfile -d '' -t files < <(
		find "${scan_targets[@]}" \
			\( -name '.git' -o -name 'old' \) -prune -o \
			-type f \( \
				-name '*.bash' -o \
				-name '*.sh' -o \
				-path '*/etc/*' -o \
				\( \( -path '*/bin/*' -o -path '*/tests/*' \) -perm /111 \) \
			\) -print0 | sort -z
	)

	if (( ${#files[@]} == 0 )); then
		msg_warn "No shell scripts found in" "${scan_targets[*]}"
		return 0
	fi

	msg_info "Running ShellCheck on" "${#files[@]} files..."
	if shellcheck -x -s bash -P "$LIBSH_HOME" "${files[@]}"; then
		msg_info "ShellCheck passed" "(0 warnings)"
	else
		msg_fatal "ShellCheck reported issues" "fix warnings above"
	fi
}

run_tests() {
	local -a suites=()
	mapfile -d '' -t suites < <(
		find "$TESTS_DIR" -maxdepth 1 -type f \( -name 'test_*.bash' -o \( -name 'test_*' -perm /111 \) \) -print0 | sort -z
	)

	if (( ${#suites[@]} == 0 )); then
		msg_fatal "No test suites found in" "$TESTS_DIR"
	fi

	local suite="" failed=0
	for suite in "${suites[@]}"; do
		msg_info "Running test suite" "${suite##*/}"
		if ! bash "$suite"; then
			msg_error "Test suite failed:" "${suite##*/}"
			((failed += 1))
		fi
	done

	if (( failed > 0 )); then
		msg_fatal "$failed of ${#suites[@]} test suite(s)" "failed"
	fi
}

main() {
	local lint_only=0
	local -a targets=()

	while (( $# > 0 )); do
		case "$1" in
			-l|--lint-only)
				lint_only=1
				shift
				;;
			-h|--help)
				msg_usage "Usage:" "${0##*/}" "[-l|--lint-only] [dir_or_file ...]"
				return 0
				;;
			*)
				targets+=("$1")
				shift
				;;
		esac
	done

	run_shellcheck "${targets[@]}"

	if (( lint_only == 0 && ${#targets[@]} == 0 )); then
		run_tests
	fi

	msg_info "All checks passed" "ready to commit"
}

main "$@"

