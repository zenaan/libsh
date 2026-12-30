# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/sys/power.bash
# @version 0.1.0
# @brief System suspend/resume event monitor with systemd-logind delay inhibitor.
# @description
#   Monitors `org.freedesktop.login1` `PrepareForSleep` D-Bus signals via a
#   persistent `gdbus monitor` stream while holding a `systemd-inhibit --mode=delay`
#   sleep lock. Emits `POWER SUSPEND` and `POWER RESUME` lines to a multiplexed
#   event file descriptor and releases the delay inhibitor cleanly when the caller
#   acknowledges suspend completion via `power_suspend_ack`.

libsh guard && return 0
[[ -v SYS_POWER_VERSION ]] || readonly SYS_POWER_VERSION="0.1.0"

libsh source core/msg core/trap

_SYS_POWER_PID=""
_SYS_POWER_ACK_FIFO=""
_SYS_POWER_CLEANED=0

_sys_power_feeder() {
	local out_fd="$1" ack_fifo="$2" who="$3" why="$4" ack_timeout="$5"
	local inhibit_pid=""
	trap 'kill "${inhibit_pid:-}" $(jobs -p) 2>/dev/null || true; exit 0' TERM INT

	_sys_power_arm_inhibit() {
		if [[ -z "${inhibit_pid:-}" ]] || ! kill -0 "$inhibit_pid" 2>/dev/null; then
			systemd-inhibit --what=sleep --who="$who" \
				--why="$why" \
				--mode=delay \
				cat "$ack_fifo" </dev/null >/dev/null 2>&1 &
			inhibit_pid=$!
		fi
	}

	_sys_power_arm_inhibit

	local line=""
	while IFS= read -r line; do
		case "$line" in
			*"PrepareForSleep (true,)"*)
				printf 'POWER SUSPEND\n' >&"$out_fd"
				if [[ -n "${inhibit_pid:-}" ]]; then
					( sleep "$ack_timeout"; printf 'TIMEOUT\n' > "$ack_fifo" 2>/dev/null || true ) &
					local _wd_pid=$!
					wait "$inhibit_pid" 2>/dev/null || true
					kill "$_wd_pid" 2>/dev/null || true
					wait "$_wd_pid" 2>/dev/null || true
					inhibit_pid=""
				fi
				;;
			*"PrepareForSleep (false,)"*)
				printf 'POWER RESUME\n' >&"$out_fd"
				_sys_power_arm_inhibit
				;;
		esac
	done < <(exec gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 2>/dev/null)
}

export -f _sys_power_feeder

# @description Stop the background power event watcher and remove its ACK FIFO.
# @exitcode 0 Always succeeds.
power_watch_stop() {
	(( _SYS_POWER_CLEANED++ )) && return 0
	if [[ -n "${_SYS_POWER_PID:-}" ]] && kill -0 "$_SYS_POWER_PID" 2>/dev/null; then
		disown "$_SYS_POWER_PID" 2>/dev/null || true
		kill -TERM "$_SYS_POWER_PID" 2>/dev/null || true
	fi
	_SYS_POWER_PID=""
	if [[ -n "${_SYS_POWER_ACK_FIFO:-}" ]]; then
		rm -f -- "$_SYS_POWER_ACK_FIFO"
		_SYS_POWER_ACK_FIFO=""
	fi
	return 0
}

# @description Start watching system suspend/resume events and emit `POWER SUSPEND` / `POWER RESUME` to `<out_fd>`.
#
# @example
#   power_watch_start "$mux_wfd" "fob:power" "Turn off control surface LEDs before sleep"
#
# @arg $1 int Writable file descriptor receiving `POWER SUSPEND` and `POWER RESUME` lines.
# @arg $2 string Inhibitor `--who` label (defaults to `${APP_NAME:-libsh}:power`).
# @arg $3 string Inhibitor `--why` description (defaults to `"Prepare daemon state before sleep"`).
# @arg $4 int Maximum seconds to hold the sleep delay lock awaiting `power_suspend_ack` (defaults to `10`).
# @arg $5 string Optional custom ACK FIFO path (auto-created in runtime dir if omitted).
# @exitcode 0 Watcher started (or cleanly skipped if `gdbus`/`systemd-inhibit` unavailable).
# @exitcode 1 Missing `<out_fd>` argument or FIFO creation failure.
power_watch_start() {
	local out_fd="${1:-}"
	local who="${2:-${APP_NAME:-libsh}:power}"
	local why="${3:-Prepare daemon state before sleep}"
	local ack_timeout="${4:-10}"
	local ack_fifo="${5:-}"

	[[ -n "$out_fd" ]] || return 1

	if ! command -v gdbus >/dev/null 2>&1 || ! command -v systemd-inhibit >/dev/null 2>&1; then
		(( ${DEBUG:-0} > 0 )) && msg_debug "sys/power: Power monitor disabled:" "'gdbus' or 'systemd-inhibit' not found"
		return 0
	fi

	if [[ -z "$ack_fifo" ]]; then
		local run_dir="${XDG_RUNTIME_DIR:-/dev/shm}"
		ack_fifo="$(mktemp -u "${run_dir}/${USER}-${APP_NAME:-libsh}-power.XXXXXX.ack")"
	fi

	rm -f -- "$ack_fifo"
	mkfifo -m 600 -- "$ack_fifo" || return 1

	_SYS_POWER_ACK_FIFO="$ack_fifo"
	_SYS_POWER_CLEANED=0
	trap_on_exit power_watch_stop

	(
		if [[ -n "${LIBSH_LOCK_FD:-}" ]]; then
			exec {LIBSH_LOCK_FD}<&-
		fi
		if [[ -n "${lock_fd:-}" ]]; then
			exec {lock_fd}<&-
		fi
		exec bash -c '_sys_power_feeder "$@"' "$who" "$out_fd" "$ack_fifo" "$who" "$why" "$ack_timeout"
	) 2>/dev/null &
	_SYS_POWER_PID=$!
	return 0
}

# @description Release the active `systemd-inhibit` sleep delay lock after completing suspend cleanup.
# @exitcode 0 Always succeeds.
power_suspend_ack() {
	if [[ -n "${_SYS_POWER_ACK_FIFO:-}" && -p "$_SYS_POWER_ACK_FIFO" ]]; then
		printf 'OK\n' > "$_SYS_POWER_ACK_FIFO" 2>/dev/null || true
	fi
	return 0
}
