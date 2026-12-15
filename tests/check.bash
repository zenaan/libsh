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

: "${LIBSH_HOME:="${TESTS_DIR%/*}"}"
: "${LIBSH_PATH:="$LIBSH_HOME/lib"}"

libsh source core/msg
msg_cmd "LIBSH_HOME=$LIBSH_HOME LIBSH_PATH=$LIBSH_PATH TESTS_DIR=$TESTS_DIR"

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
		msg_warn "No shell script library files found in" "${scan_targets[*]}"
		return 0
	fi

	msg_info "Running ShellCheck on" "${#files[@]} files:" "${files[@]}"
	#msg_info "Running ShellCheck on" "${#files[@]} files..."
	if PATH="$LIBSH_HOME/bin:$PATH" shellcheck -x -s bash -P "$LIBSH_HOME:$LIBSH_PATH" "${files[@]}"; then
		msg_info "ShellCheck passed" "(0 warnings)"
	else
		msg_fatal "ShellCheck reported issues" "fix warnings above"
	fi
}

run_tests() {
	local -a suites=()
	if (( $# > 0 )); then
		local raw="" resolved=""
		for raw in "$@"; do
			if [[ -f "$raw" ]]; then
				resolved="$(readlink -f -- "$raw")"
			elif [[ -f "$TESTS_DIR/$raw" ]]; then
				resolved="$(readlink -f -- "$TESTS_DIR/$raw")"
			else
				msg_fatal "Test suite not found:" "$raw"
			fi
			suites+=("$resolved")
		done
	else
		mapfile -d '' -t suites < <(
			find "$TESTS_DIR" -maxdepth 1 -type f \( -name 'test_*.bash' -o \( -name 'test_*' -perm /111 \) \) -print0 | sort -z
		)
	fi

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

check_docs() {
	if ! command -v shdoc >/dev/null 2>&1; then
		msg_warn "shdoc not installed" "skipping documentation freshness check"
		return 0
	fi

	msg_info "Checking generated docs" "(bin/gen-docs --check)..."
	if "$LIBSH_HOME/bin/gen-docs" --check; then
		msg_info "Documentation check passed" "(up to date)"
	else
		msg_fatal "Generated docs are stale" "run bin/gen-docs and commit changes"
	fi
}

main() {
	local mode=""
	local -a targets=()

	while (( $# > 0 )); do
		case "$1" in
			docs|-d|--docs-only)
				[[ -n "$mode" && "$mode" != "docs" ]] && msg_fatal "Conflicting modes:" "$mode and docs"
				mode="docs"
				shift
				;;
			lint|-l|--lint-only)
				[[ -n "$mode" && "$mode" != "lint" ]] && msg_fatal "Conflicting modes:" "$mode and lint"
				mode="lint"
				shift
				;;
			test|tests|-t|--tests-only)
				[[ -n "$mode" && "$mode" != "test" ]] && msg_fatal "Conflicting modes:" "$mode and test"
				mode="test"
				shift
				;;
			help|-h|--help)
				msg_usage "Usage:" "${0##*/}" "[lint|docs|test] [target ...]"
				return 0
				;;
			*)
				targets+=("$1")
				shift
				;;
		esac
	done

	# Default to lint-only if file/dir targets are passed without an explicit mode
	if [[ -z "$mode" && ${#targets[@]} -gt 0 ]]; then
		mode="lint"
	fi

	case "$mode" in
		docs)
			(( ${#targets[@]} > 0 )) && msg_fatal "Unexpected target arguments with 'docs':" "${targets[*]}"
			check_docs
			;;
		lint)
			run_shellcheck "${targets[@]}"
			;;
		test)
			run_tests "${targets[@]}"
			;;
		"")
			run_shellcheck
			check_docs
			run_tests
			;;
	esac

	msg_info "All checks passed" "ready to commit"
}

main "$@"

