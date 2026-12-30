#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file etc/templates/suspend-aware-daemon-template.bash
# @brief Working template for a zero-polling, suspend-aware LibSH background daemon.
# @description
#   Demonstrates:
#   - Portable LibSH bootstrap (repo checkout, $PREFIX install, or $LIBSH_HOME)
#   - Single-instance `flock` protection with `--replace` handoff
#   - Position-independent CLI option parsing (`-q|--quiet`, `--replace`, `help`, `version`)
#   - Kernel-scheduled multiplexed event loop (`core/event`) with `TICK`, `CMD`, `TIMER`, and `POWER` streams
#   - System suspend/resume delay inhibitor (`sys/power`) with clean LIFO teardown (`core/trap`)

set -euo pipefail

# Bootstrap LibSH relative to this executable (supports symlinks, $PATH, repo checkout, and $PREFIX/bin)
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
if [[ -r "${_self%/*}/../libsh.bash" ]]; then
	# shellcheck source=/dev/null
	. "${_self%/*}/../libsh.bash"
elif [[ -r "${_self%/*}/../../libsh.bash" ]]; then
	# shellcheck source=/dev/null
	. "${_self%/*}/../../libsh.bash"
elif [[ -r "${_self%/*}/../share/libsh/libsh.bash" ]]; then
	# shellcheck source=/dev/null
	. "${_self%/*}/../share/libsh/libsh.bash"
else
	# shellcheck source=/dev/null
	. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
		|| . "/usr/local/share/libsh/libsh.bash" 2>/dev/null \
		|| . "/opt/libsh/libsh.bash" 2>/dev/null \
		|| . "/usr/share/libsh/libsh.bash" 2>/dev/null \
		|| { printf 'FATAL: unable to locate libsh.bash\n' >&2; exit 1; }
fi
unset _self

libsh source core/msg core/trap core/event sys/power

readonly APP_NAME="${0##*/}"
readonly APP_VERSION="0.1.0"

STATE_DIR="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-${APP_NAME}"
mkdir -p -- "$STATE_DIR"
chmod 700 -- "$STATE_DIR"

LOCK_FILE="${STATE_DIR}/${APP_NAME}.lock"
CMD_FIFO="${STATE_DIR}/cmd.fifo"
TICK_INTERVAL="${TICK_INTERVAL:-5}"

lock_fd=""
_CLEANED=0

# --- Cleanup callback (registered via trap_on_exit; runs in LIFO order) ---
_daemon_cleanup() {
	(( _CLEANED++ )) && return 0
	rm -f -- "$CMD_FIFO"
	return 0
}

# --- Example Event Feeder: Local Command FIFO (CMD <line>) ---
_daemon_feeder_cmd() {
	trap 'exit 0' TERM INT
	local out_fd="$1" fifo="$2" line=""
	while [[ -p "$fifo" ]]; do
		while IFS= read -r line; do
			[[ -n "$line" ]] && printf 'CMD %s\n' "$line" >&"$out_fd"
		done < "$fifo" || sleep 0.1
	done
}

export -f _daemon_feeder_cmd

# --- Domain Handlers ---
on_tick() {
	(( ${DEBUG:-0} > 0 )) && msg_debug "TICK:" "periodic health check ok"
	return 0
}

on_cmd() {
	local payload="$1"
	local verb="" arg=""
	read -r verb arg _ <<< "$payload"
	case "$verb" in
		quit|stop)
			msg_info "Received quit command:" "shutting down"
			exit 0
			;;
		ping)
			msg_info "PONG" "${arg:-ok}"
			;;
		defer)
			msg_info "Scheduling delayed task:" "2.0s"
			event_timer 2.0 "delayed:${arg:-hello}"
			;;
		*)
			msg_warn "Unknown command:" "'$payload'"
			;;
	esac
}

on_timer() {
	local token="$1"
	msg_info "TIMER fired:" "$token"
}

on_suspend() {
	msg_info "System suspending:" "saving state / quiescing hardware"
	# Perform synchronous pre-sleep cleanup here before releasing the delay lock:
	power_suspend_ack
}

on_resume() {
	msg_info "System resumed:" "restoring state / waking hardware"
	# Optional short settle delay if USB/audio devices re-enumerate on wake:
	# sleep 0.5
}

main() {
	local opt_replace=0
	local -a args=()
	export MSG_QUIET="${MSG_QUIET:-0}"

	# Position-independent CLI option parsing
	while (( $# > 0 )); do
		case "$1" in
			--replace)  opt_replace=1; shift ;;
			-q|--quiet) MSG_QUIET=1; shift ;;
			-h|--help)  args+=("help"); shift ;;
			-V)         args+=("version"); shift ;;
			--)         shift; args+=("$@"); break ;;
			-*)         msg_fatal "Unknown option:" "$1" ;;
			*)          args+=("$1"); shift ;;
		esac
	done

	case "${args[0]:-run}" in
		version)
			printf '%s\n' "$APP_VERSION"
			return 0
			;;
		help)
			msg_text "$APP_NAME $APP_VERSION (LibSH $LIBSH_VERSION)"
			msg_text ""
			msg_usage "Usage:" "$APP_NAME" "[ --replace ] [ -q | --quiet ] [ run | help | version ]"
			msg_text ""
			msg_text "Send commands via: printf 'ping\\n' > $CMD_FIFO"
			return 0
			;;
		run) ;;
		*)
			msg_fatal "Unknown subcommand:" "${args[0]}"
			;;
	esac

	# Single-instance lock (with optional --replace handoff)
	exec {lock_fd}>"$LOCK_FILE" || msg_fatal "Cannot open lock file:" "$LOCK_FILE"
	if (( opt_replace )) && ! flock -n "$lock_fd"; then
		if [[ -p "$CMD_FIFO" ]]; then
			printf 'quit\n' > "$CMD_FIFO" 2>/dev/null || true
		fi
		local wait_i=0
		while (( wait_i < 40 )) && ! flock -n "$lock_fd"; do
			sleep 0.05
			(( ++wait_i ))
		done
	fi
	if ! flock -n "$lock_fd"; then
		msg_fatal "Another instance of $APP_NAME is already running" "(lock: $LOCK_FILE)"
	fi

	trap_on_exit _daemon_cleanup

	# Open multiplexed event stream & spawn feeders
	event_mux_open "$STATE_DIR" || msg_fatal "Failed to open event multiplexer" ""

	rm -f -- "$CMD_FIFO"
	mkfifo -m 600 -- "$CMD_FIFO"

	event_spawn_tick   "${APP_NAME}:tick"  "$TICK_INTERVAL" "TICK" "check"
	event_spawn_feeder "${APP_NAME}:cmd"   _daemon_feeder_cmd "$CMD_FIFO"
	power_watch_start  "$EVENT_MUX_WFD"    "${APP_NAME}:power" "Quiesce $APP_NAME before sleep"

	msg_info "$APP_NAME started" "(CMD FIFO: $CMD_FIFO)"

	# Kernel-scheduled event loop (0% idle CPU)
	local tag="" payload=""
	while event_read tag payload; do
		case "$tag" in
			TICK)  on_tick ;;
			CMD)   on_cmd "$payload" ;;
			TIMER) on_timer "$payload" ;;
			POWER)
				case "$payload" in
					SUSPEND) on_suspend ;;
					RESUME)  on_resume ;;
				esac
				;;
		esac
	done
}

main "$@"
