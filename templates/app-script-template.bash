#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: MIT
# This is an example/ template file - change the above lines, and any other lines in your copy of this file, to suit yoru needs.

set -euo pipefail

# An exemple app template for standalone scripts using an installed LibSH,
# with in-repo bootstrap included as a commented-out block for apps distributed
# inside a LibSH checkout.

# Bootstrap installed LibSH (checks LIBSH_HOME, XDG_DATA_HOME, /usr/local/share, /opt)
# shellcheck source=/dev/null
. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
	|| . "/usr/local/share/libsh/libsh.bash" 2>/dev/null \
	|| . "/opt/libsh/libsh.bash" \
	|| { printf 'FATAL: unable to locate libsh.bash\n' >&2; exit 1; }

# For apps distributed inside a LibSH project repo/tarball, use this instead:
# _self="${BASH_SOURCE[0]}"
# [[ -L "$_self" ]] && _self="$(readlink -f -- "$_self")"
# [[ "$_self" != */* ]] && _self="./$_self"
# # shellcheck source=../libsh.bash
# . "${_self%/*}/../libsh.bash" && unset _self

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

	[[ -n "$target" ]] || msg_fatal -e 2 "Missing required argument:" "<target>"

	trap_on_exit cleanup

	msg_info "Starting" "$APP_NAME" "on target: $target"
	msg_debug "Verbose logging enabled"
}

main "$@"

