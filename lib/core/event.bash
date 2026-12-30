# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/event.bash
# @version 0.1.0
# @brief Zero-polling multiplexed event loop and background feeder manager.
# @description
#   Provides an anonymous kernel-scheduled FIFO multiplexer (`EVENT_MUX_RFD` /
#   `EVENT_MUX_WFD`), background feeder lifecycle helpers (`event_spawn_feeder`),
#   periodic tick generators (`event_spawn_tick`), and one-shot delayed timers
#   (`event_timer`), with automatic LIFO teardown via `core/trap`.

libsh guard && return 0
[[ -v CORE_EVENT_VERSION ]] || readonly CORE_EVENT_VERSION="0.1.0"

libsh source core/msg core/trap

EVENT_MUX_RFD=""
EVENT_MUX_WFD=""
declare -ga _EVENT_FEEDER_PIDS=()
_EVENT_CLEANED=0

_event_tick_worker() {
	trap 'exit 0' TERM INT
	local out_fd="$1" interval="$2" tag="${3:-TICK}" payload="${4:-check}"
	while sleep "$interval"; do
		printf '%s %s\n' "$tag" "$payload" >&"$out_fd"
	done
}

export -f _event_tick_worker

# @description Stop all registered event feeders and close the multiplexed event stream FDs.
# @exitcode 0 Always succeeds.
event_mux_close() {
	(( _EVENT_CLEANED++ )) && return 0

	local pid=""
	for pid in "${_EVENT_FEEDER_PIDS[@]}"; do
		if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
			disown "$pid" 2>/dev/null || true
			pkill -TERM -P "$pid" 2>/dev/null || true
			kill -TERM "$pid" 2>/dev/null || true
		fi
	done
	_EVENT_FEEDER_PIDS=()

	if [[ -n "${EVENT_MUX_WFD:-}" ]]; then
		{ exec {EVENT_MUX_WFD}>&-; } 2>/dev/null || true
		EVENT_MUX_WFD=""
	fi
	if [[ -n "${EVENT_MUX_RFD:-}" ]]; then
		{ exec {EVENT_MUX_RFD}<&-; } 2>/dev/null || true
		EVENT_MUX_RFD=""
	fi
	return 0
}

# @description Open an anonymous kernel-scheduled FIFO pair (`EVENT_MUX_RFD` and `EVENT_MUX_WFD`).
#   Automatically registers `event_mux_close` on `trap_on_exit`.
#
# @example
#   event_mux_open
#   while event_read tag payload; do ...; done
#
# @arg $1 string Optional runtime directory override (defaults to `${XDG_RUNTIME_DIR:-/dev/shm}`).
# @exitcode 0 Multiplexed pipe opened and registered for cleanup.
# @exitcode 1 Failed to create or open the anonymous FIFO.
# shellcheck disable=SC2120
event_mux_open() {
	local run_dir="${1:-${XDG_RUNTIME_DIR:-/dev/shm}}"
	local fifo=""
	fifo="$(mktemp -u "${run_dir}/${USER}-${APP_NAME:-libsh}.mux.XXXXXX.fifo")"
	mkfifo -m 600 -- "$fifo" || return 1

	exec {EVENT_MUX_RFD}<>"$fifo" || { rm -f -- "$fifo"; return 1; }
	exec {EVENT_MUX_WFD}>"$fifo" || { exec {EVENT_MUX_RFD}<&-; rm -f -- "$fifo"; return 1; }
	rm -f -- "$fifo"

	_EVENT_FEEDER_PIDS=()
	_EVENT_CLEANED=0
	trap_on_exit event_mux_close
	return 0
}

# @description Spawn an exported shell function as a tracked background feeder writing to `EVENT_MUX_WFD`.
#   Closes `${lock_fd}` in the child if present so single-instance flock descriptors are never inherited.
#
# @example
#   export -f _my_feeder
#   event_spawn_feeder "myapp:host" _my_feeder "$LISTENER_PORT"
#
# @arg $1 string Process label shown in `ps` (`$0` of the spawned `bash -c` worker, e.g. `fob:host`).
# @arg $2 string Exported shell function name to execute; receives `$EVENT_MUX_WFD` as `$1`, followed by remaining args.
# @arg $@ any Additional arguments forwarded to `<fn>`.
# @exitcode 0 Feeder started and PID recorded.
# @exitcode 1 `EVENT_MUX_WFD` not open or missing function name.
event_spawn_feeder() {
	local label="${1:-}" fn="${2:-}"
	[[ -n "${EVENT_MUX_WFD:-}" && -n "$label" && -n "$fn" ]] || return 1
	shift 2

	local cmd_str
	printf -v cmd_str '%q "$@"' "$fn"

	(
		if [[ -n "${LIBSH_LOCK_FD:-}" ]]; then
			exec {LIBSH_LOCK_FD}<&-
		fi
		if [[ -n "${lock_fd:-}" ]]; then
			exec {lock_fd}<&-
		fi
		exec bash -c "$cmd_str" "$label" "$EVENT_MUX_WFD" "$@"
	) 2>/dev/null &
	_EVENT_FEEDER_PIDS+=("$!")
	return 0
}

# @description Start a low-frequency periodic timer feeder emitting `<tag> <payload>` lines.
#
# @example
#   event_spawn_tick "fob:tick" 2 "TICK" "check"
#
# @arg $1 string Process label shown in `ps` (e.g. `fob:tick`).
# @arg $2 string Sleep interval in seconds (integer or float, e.g. `2` or `0.5`).
# @arg $3 string Event tag (defaults to `TICK`).
# @arg $4 string Event payload (defaults to `check`).
# @exitcode 0 Tick feeder started.
event_spawn_tick() {
	local label="${1:-${APP_NAME:-libsh}:tick}"
	local interval="${2:-1}"
	local tag="${3:-TICK}"
	local payload="${4:-check}"
	event_spawn_feeder "$label" _event_tick_worker "$interval" "$tag" "$payload"
}

# @description Schedule a one-shot non-blocking timer emitting `TIMER <token>` onto `EVENT_MUX_WFD`.
#
# @example
#   event_timer 0.35 "fp1:btn_shift:hold"
#
# @arg $1 string Delay in seconds (integer or float).
# @arg $2 string Opaque timer token returned as `$payload` when `tag == TIMER`.
# @exitcode 0 Timer scheduled.
event_timer() {
	local sec="${1:-}" token="${2:-}"
	[[ -n "${EVENT_MUX_WFD:-}" && -n "$sec" && -n "$token" ]] || return 0
	(
		if [[ -n "${LIBSH_LOCK_FD:-}" ]]; then
			exec {LIBSH_LOCK_FD}<&-
		fi
		if [[ -n "${lock_fd:-}" ]]; then
			exec {lock_fd}<&-
		fi
		sleep "$sec" && printf 'TIMER %s\n' "$token" >&"$EVENT_MUX_WFD"
	) 2>/dev/null &
}

# @description Read the next `<tag> <payload>` event from `EVENT_MUX_RFD` (blocks in kernel with 0% CPU).
#
# @example
#   while event_read tag payload; do
#       case "$tag" in ... esac
#   done
#
# @arg $1 string Name of caller variable (`local -n`) to receive the event tag.
# @arg $2 string Name of caller variable (`local -n`) to receive the remainder of the line as payload.
# @exitcode 0 Event read successfully.
# @exitcode 1 EOF or `EVENT_MUX_RFD` closed.
event_read() {
	local -n _core_event_read_tag="$1"
	local -n _core_event_read_payload="$2"
	[[ -n "${EVENT_MUX_RFD:-}" ]] || return 1
	IFS=' ' read -r _core_event_read_tag _core_event_read_payload <&"$EVENT_MUX_RFD"
}
