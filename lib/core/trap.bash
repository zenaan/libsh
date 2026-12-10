# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH core/trap - composable LIFO EXIT cleanup stack with signal forwarding
#
# Functions:
#  - trap_on_exit <callback_fn>   Register a function to run on EXIT (LIFO order)
#  - trap_init                    Install EXIT/INT/TERM handlers - called automatically by trap_on_exit()
#
# Usage example:
#   libsh use "core/trap"
#   cleanup_tmp() { rm -rf -- "$TMP_DIR"; }
#   trap_on_exit cleanup_tmp

libsh guard && return 0

declare -ga _TRAP_EXIT_STACK=()
_TRAP_INSTALLED=0

_trap_run_exit() {
	local rc=$?
	trap - EXIT INT TERM

	local idx=""
	for (( idx=${#_TRAP_EXIT_STACK[@]} - 1; idx >= 0; idx-- )); do
		"${_TRAP_EXIT_STACK[$idx]}" || true
	done

	exit "$rc"
}

# Install unified EXIT, INT, and TERM traps once
trap_init() {
	(( _TRAP_INSTALLED )) && return 0
	trap _trap_run_exit EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	_TRAP_INSTALLED=1
}

# Register a cleanup callback to execute on EXIT (in LIFO order)
trap_on_exit() {
	local fn="${1:-}"
	[[ -n "$fn" ]] || return 1
	trap_init
	_TRAP_EXIT_STACK+=("$fn")
}

