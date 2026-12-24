#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: MIT
# This is an example/ template file - change to suit your needs.

set -euo pipefail   # for the spectrum

# An example app template for standalone scripts using an installed LibSH,
# with in-repo bootstrap included as a commented-out block for apps distributed
# inside a LibSH checkout.

# Bootstrap installed LibSH (checks LIBSH_HOME, XDG_DATA_HOME, /usr/local/share, /opt, /usr/share)
# shellcheck source=/dev/null
. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
	|| . "/usr/local/share/libsh/libsh.bash" 2>/dev/null \
	|| . "/opt/libsh/libsh.bash" 2>/dev/null \
	|| . "/usr/share/libsh/libsh.bash" 2>/dev/null \
	|| { printf 'FATAL: unable to locate libsh.bash\n' >&2; exit 1; }

# Alternative: for apps in `bin/` inside a LibSH repo or FHS prefix (`<prefix>/bin` + `<prefix>/share/libsh`):
#_self="${BASH_SOURCE[0]}"
#[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
#[[ "$_self" != */* ]] && _self="./$_self"
#if [[ -r "${_self%/*}/../libsh.bash" ]]; then
#	. "${_self%/*}/../libsh.bash"
#elif [[ -r "${_self%/*}/../share/libsh/libsh.bash" ]]; then
#	# shellcheck source=/dev/null
#	. "${_self%/*}/../share/libsh/libsh.bash"
#else
#	printf 'FATAL: unable to locate libsh.bash\n' >&2
#	exit 1
#fi
#unset _self

#, . core/msg core/trap           # idiomatic form
libsh source core/msg core/trap   # canonical form

readonly APP_NAME="${0##*/}"

usage() {
	msg_usage "Usage:" "$APP_NAME" "[-v|--verbose] [-h|--help] <target>"
	msg_text ""
	msg_text "Options:"
	msg_text "  -v, --verbose   Enable debug output (sets DEBUG=1)"
	msg_text "  -h, --help      Show this help message and exit"
}

cleanup() {
	msg_debug "Cleaning up resources for" "$APP_NAME"
}

main() {
	local target=""

	while (( $# > 0 )); do
		case "$1" in
			-v|--verbose)
				export DEBUG=1
				shift
				;;
			help|-h|--help)
				usage
				return 0
				;;
			--)
				shift
				break
				;;
			-*)
				msg_fatal -e 2 "Unknown option:" "$1" "- what were you thinking?"
				;;
			*)
				[[ -z "$target" ]] || msg_fatal -e 2 "Unexpected extra argument:" "$1"
				target="$1"
				shift
				;;
		esac
	done

	while (( $# > 0 )); do
		[[ -z "$target" ]] || msg_fatal -e 2 "Unexpected extra argument:" "$1"
		target="$1"
		shift
	done

	[[ -n "$target" ]] || msg_fatal -e 2 "Missing required argument:" "<target>"

	# trap_on_exit cleanup is registered after argument validation ([[ -n "$target" ]] ||
	# msg_fatal ...). This is good practice - if CLI args are invalid, it exits immediately
	# without running unnecessary resource teardown:
	trap_on_exit cleanup

	msg_info "Starting" "$APP_NAME" "on target: $target"
	msg_debug "Verbose logging enabled"
}

main "$@"
