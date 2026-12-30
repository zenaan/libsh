# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/lock.bash
# @version 0.1.0
# @brief Single-instance advisory file locking (`flock`) with optional `--replace` handoff.
# @description
#   Provides non-blocking single-instance locking (`lock_acquire`) with optional
#   graceful replacement of an existing running instance via a control FIFO or PID
#   signal, automatic LIFO cleanup via `core/trap` (`lock_release`), and child-process
#   descriptor hygiene (`lock_close_inherited`).

libsh guard && return 0
[[ -v CORE_LOCK_VERSION ]] || readonly CORE_LOCK_VERSION="0.1.0"

libsh source core/msg core/trap

LIBSH_LOCK_FD=""
_CORE_LOCK_FILE=""
_CORE_LOCK_CLEANED=0

# @description Close any inherited lock file descriptor inside a forked child or subshell.
# @exitcode 0 Always succeeds.
lock_close_inherited() {
	if [[ -n "${LIBSH_LOCK_FD:-}" ]]; then
		{ exec {LIBSH_LOCK_FD}<&-; } 2>/dev/null || true
		LIBSH_LOCK_FD=""
	fi
	return 0
}

# @description Release the active advisory lock and close `LIBSH_LOCK_FD`.
# @exitcode 0 Always succeeds.
lock_release() {
	(( _CORE_LOCK_CLEANED++ )) && return 0
	if [[ -n "${LIBSH_LOCK_FD:-}" ]]; then
		flock -u "$LIBSH_LOCK_FD" 2>/dev/null || true
		{ exec {LIBSH_LOCK_FD}<&-; } 2>/dev/null || true
		LIBSH_LOCK_FD=""
	fi
	_CORE_LOCK_FILE=""
	return 0
}

# @description Acquire an exclusive non-blocking single-instance lock on `<lock_file>`.
#   When `replace=1` and `<lock_file>` is already held, optionally sends `<quit_cmd>`
#   to `<cmd_fifo>` (or `SIGTERM` to the recorded holder PID) and waits up to
#   `<wait_steps> * 0.05s` for the previous instance to release the lock.
#   Writes the current PID (`$$`) into `<lock_file>` once acquired and registers
#   `lock_release` via `trap_on_exit`.
#
# @example
#   lock_acquire "$FOB_LOCK_FILE" "$opt_replace" "$FOB_CMD_FIFO" "quit"
#
# @arg $1 string Path to the lock file.
# @arg $2 int Set to `1` to request graceful replacement of an existing instance (default `0`).
# @arg $3 string Optional control FIFO path to send `<quit_cmd>` to when `replace=1`.
# @arg $4 string Command string written to `<cmd_fifo>` on replace (default `"quit"`).
# @arg $5 int Maximum `0.05s` polling iterations to wait for handoff (default `40`, i.e. 2.0s).
# @stderr Fatal diagnostic if `<lock_file>` cannot be opened or is already locked.
# @exitcode 0 Exclusive lock acquired and PID written.
# @exitcode 1 Missing `<lock_file>` argument.
lock_acquire() {
	local lock_file="${1:-}"
	local replace="${2:-0}"
	local cmd_fifo="${3:-}"
	local quit_cmd="${4:-quit}"
	local max_wait="${5:-40}"

	[[ -n "$lock_file" ]] || return 1

	local lock_dir="${lock_file%/*}"
	if [[ "$lock_file" == */* && -n "$lock_dir" && ! -d "$lock_dir" ]]; then
		mkdir -p -- "$lock_dir"
	fi

	exec {LIBSH_LOCK_FD}<>"$lock_file" || msg_fatal "Cannot open lock file:" "$lock_file"
	export LIBSH_LOCK_FD

	if (( replace )) && ! flock -n "$LIBSH_LOCK_FD"; then
		local sent_signal=0
		if [[ -n "$cmd_fifo" && -p "$cmd_fifo" ]]; then
			if printf '%s\n' "$quit_cmd" > "$cmd_fifo" 2>/dev/null; then
				sent_signal=1
			fi
		fi
		if (( ! sent_signal )) && [[ -r "$lock_file" ]]; then
			local old_pid=""
			IFS= read -r old_pid < "$lock_file" || true
			if [[ "$old_pid" =~ ^[0-9]+$ ]] && (( old_pid != $$ )) && kill -0 "$old_pid" 2>/dev/null; then
				kill -TERM "$old_pid" 2>/dev/null || true
			fi
		fi

		local wait_i=0
		while (( wait_i < max_wait )) && ! flock -n "$LIBSH_LOCK_FD"; do
			sleep 0.05
			(( ++wait_i ))
		done
	fi

	if ! flock -n "$LIBSH_LOCK_FD"; then
		msg_fatal "Another instance of ${APP_NAME:-${0##*/}} is already running" "(lock: $lock_file)"
	fi

	if ! flock -n "$LIBSH_LOCK_FD"; then
		msg_fatal "Another instance of ${APP_NAME:-${0##*/}} is already running" "(lock: $lock_file)"
	fi

	: > "$lock_file"
	printf '%s\n' "$$" >&"$LIBSH_LOCK_FD"
	_CORE_LOCK_FILE="$lock_file"
	_CORE_LOCK_CLEANED=0
	trap_on_exit lock_release
	return 0
}
