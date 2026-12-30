# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/shm/state.bash
# @version 0.1.0
# @brief Atomic file-backed state persistence (designed for `/dev/shm` or tmpfs).
# @description
#   Provides lightweight key-free state file helpers (`shm_state_get` and `shm_state_set`)
#   with zero subshells on normal reads, using temporary file creation and atomic
#   rename so concurrent readers never observe half-written state files.

libsh guard && return 0
[[ -v SHM_STATE_VERSION ]] || readonly SHM_STATE_VERSION="0.1.0"

libsh source core/msg

# @description Read a state file into a caller nameref variable with zero subshells on normal reads,
#   initializing with a default value if the file is missing or empty.
#
# @example
#   shm_state_get current_vol "/dev/shm/zudio.vol" "0.75"
#
# @arg $1 string Name of the caller variable to populate
# @arg $2 string Path to the state file.
# @arg $3 string Default value written and returned if the file does not exist or is empty.
#
# @stderr Error diagnostic on invalid argument count or colliding nameref name.
# @exitcode 0 State value retrieved or initialized successfully.
# @exitcode 1 Invalid arguments or nameref collision.
shm_state_get() {
	if (( $# < 3 )) || [[ -z "${1:-}" || -z "${2:-}" ]]; then
		msg_error "shm/state shm_state_get():" "expected <STATE_VAR> <STATE_FILE> <DEFAULT>."
		return 1
	fi

	local -n _shm_state_get_out="$1"
	local _ssg_file="$2" _ssg_default="$3" _ssg_val=""

	if [[ -s "$_ssg_file" ]]; then
		read -r _ssg_val < "$_ssg_file" || true
	else
		shm_state_set "$_ssg_file" "$_ssg_default" || return $?
		_ssg_val="$_ssg_default"
	fi

	_shm_state_get_out="${_ssg_val:-$_ssg_default}"
}

# @description Atomically write a value to a state file via temp-file rename (safe for concurrent readers in tmpfs).
#
# @example
#   shm_state_set "/dev/shm/zudio.vol" "0.42"
#
# @arg $1 string Destination path of the state file.
# @arg $2 string Value to write (may be an empty string).
#
# @stderr Error diagnostic on invalid arguments, or fatal message if the write fails.
# @exitcode 0 State written atomically.
# @exitcode 1 Missing arguments.
# @exitcode 91 Fatal write or rename failure (triggers `msg_fatal -e 91`).
shm_state_set() {
	if (( $# < 2 )) || [[ -z "${1:-}" ]]; then
		msg_error "shm/state shm_state_set():" "expected <STATE_FILE> <VALUE>."
		return 1
	fi

	local file="$1" val="$2"
	local tmp="${file}.tmp.${BASHPID:-$$}"

	if ! { printf '%s\n' "$val" > "$tmp" && mv -f -- "$tmp" "$file"; }; then
		rm -f -- "$tmp" 2>/dev/null || true
		msg_fatal -e 91 "shm/state shm_state_set():" "could not write state '$val' to '$file'."
	fi
}
