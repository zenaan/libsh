# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH core/trap - composable LIFO EXIT cleanup stack with signal forwarding
#
# Functions:
#  - trap_on_exit <callback_fn>   Register a function to run on EXIT (LIFO order)
#  - trap_init                    Install EXIT/INT/TERM handlers - called automatically by trap_on_exit()
#
# Usage example:
#   libsh source core/trap  # (canonical)
#   , . core/trap           # (alternative short form)
#   cleanup_tmp() { rm -rf -- "$TMP_DIR"; }
#   trap_on_exit cleanup_tmp

# @file lib/core/trap.bash
# @version 0.1.0
# @brief Composable LIFO EXIT cleanup stack with INT/TERM signal forwarding.
# @description
#   Allows multiple modules and scripts to register teardown functions safely
#   without overwriting earlier `trap ... EXIT` handlers. Executes callbacks
#   in reverse registration (LIFO) order, preserves the script's original exit
#   code, and forwards `INT` (130) and `TERM` (143) signals through the stack.

libsh guard && return 0
[[ -v CORE_TRAP_VERSION ]] || readonly CORE_TRAP_VERSION="0.1.0"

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

# Install unified EXIT, INT, and TERM traps once - called automatically by trap_on_exit()
trap_init() {
	(( _TRAP_INSTALLED )) && return 0
	trap _trap_run_exit EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	_TRAP_INSTALLED=1
}

# @description Register a cleanup function to execute on script exit in LIFO order.
#
# @example
#   cleanup_tmp() { rm -rf -- "$TMP_DIR"; }
#   trap_on_exit cleanup_tmp
#
# @arg $1 string Name of an existing shell function to invoke during teardown.
#
# @stderr Error diagnostic if `$1` is empty or invalid.
# @exitcode 0 Callback registered successfully.
# @exitcode 1 Missing or empty function name argument.
trap_on_exit() {
	local fn="${1:-}"
	[[ -n "$fn" ]] || return 1
	trap_init
	_TRAP_EXIT_STACK+=("$fn")
}

