# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH shm/state - zero-subshell state file initialization and atomic updates
#
# Functions:
#  - state_get <out_var> <state_file> <default_val>
#  - state_set <state_file> <value>
#
# Usage example:
#   STATE_FILE="${XDG_RUNTIME_DIR:-/dev/shm}/faderport-vol.state"
#   state_get cur_vol "$STATE_FILE" "1.0"
#   state_set "$STATE_FILE" "$new_vol"

# @file lib/shm/state.bash
# @brief Atomic file-backed state persistence (designed for `/dev/shm` or tmpfs).
# @description
#   Provides lightweight key-free state file helpers (`state_get` and `state_set`)
#   using temporary file creation and atomic rename so concurrent readers never
#   observe half-written state files.

libsh guard && return 0

libsh source core/msg

# Read state from <state_file> into <out_var>, initializing with <default_val>
# if missing or empty. Zero subshells on normal reads.
# @description Read a state file into a caller nameref variable, initializing with a default if missing or empty.
#
# @example
#   state_get current_vol "/dev/shm/zudio.vol" "0.75"
#
# @arg $1 string Name of the caller variable to populate (must not collide with `_state_out`).
# @arg $2 string Path to the state file.
# @arg $3 string Default value written and returned if the file does not exist or is empty.
#
# @stderr Error diagnostic on invalid argument count or colliding nameref name.
# @exitcode 0 State value retrieved or initialized successfully.
# @exitcode 1 Invalid arguments or nameref collision.
state_get() {
	if (( $# < 3 )) || [[ -z "${1:-}" || "$1" == "_state_out" || -z "${2:-}" ]]; then
		msg_error "shm/state state_get():" "expected <STATE_VAR> <STATE_FILE> <DEFAULT>."
		return 1
	fi

	local -n _state_out="$1"
	local file="$2" default="$3" val=""

	if [[ -s "$file" ]]; then
		read -r val < "$file" || true
	else
		state_set "$file" "$default" || return $?
		val="$default"
	fi

	_state_out="${val:-$default}"
}

# Atomically write <value> to <state_file> (safe for concurrent readers in tmpfs).
# @description Atomically write a value to a state file via temp-file rename.
#
# @example
#   state_set "/dev/shm/zudio.vol" "0.42"
#
# @arg $1 string Destination path of the state file.
# @arg $2 string Value to write (may be an empty string).
#
# @stderr Error diagnostic on invalid arguments, or fatal message if the write fails.
# @exitcode 0 State written atomically.
# @exitcode 1 Missing arguments.
# @exitcode 91 Fatal write or rename failure (triggers `msg_fatal -e 91`).
state_set() {
	if (( $# < 2 )) || [[ -z "${1:-}" ]]; then
		msg_error "shm/state state_set():" "expected <STATE_FILE> <VALUE>."
		return 1
	fi

	local file="$1" val="$2"
	local tmp="${file}.tmp.${BASHPID:-$$}"

	if ! { printf '%s\n' "$val" > "$tmp" && mv -f -- "$tmp" "$file"; }; then
		rm -f -- "$tmp" 2>/dev/null || true
		msg_fatal -e 91 "shm/state state_set():" "could not write state '$val' to '$file'."
	fi
}
