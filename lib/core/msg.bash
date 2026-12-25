# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/msg.bash
# @version 0.1.0
# @brief Stream-aware, theme-adaptive structured diagnostic logging for LibSH.
# @description
#   Provides zero-subshell diagnostic logging (`msg_info`, `msg_warn`, `msg_error`,
#   `msg_debug`, `msg_cmd`), usage formatting (`msg_usage`), plain output (`msg_text`),
#   and clean fatal termination (`msg_fatal`). Automatically resolves dark/light
#   ANSI themes via `MSG_THEME` or `COLORFGBG` and respects `NO_COLOR` and `FORCE_COLOR`.

# LibSH core/msg - output messages:
#  - text, usage, cmd, debug, info, warn, error, fatal
#
# Optional -e <exit_code> (0-255) as first arg of msg_fatal.
#
# Key design properties:
#  - Zero subshells: _msg_fmt writes directly to _MSG_OUT instead of $(...).
#  - Clean namespace: _MSG_THEME is unset immediately after setting readonly
#    color constants to minimize caller namespace pollution.
#  - Robust msg_fatal -e <exit_code> parsing with shift guarding and integer validation.
#  - Pure 16-color ANSI palette with "dark" (default) and "light" themes.
#  - Theme resolution: MSG_THEME ("light"|"dark") > COLORFGBG fallback > "dark".
#  - Color resolution: FORCE_COLOR=1 > NO_COLOR (non-empty) > interactive TTY check.
#  - Stream-aware TTY checks (fd 2 for diagnostics, fd 1 for msg_usage).
#  - Consistent 7-column prefix alignment across all diagnostic levels.

libsh guard && return 0
[[ -v CORE_MSG_VERSION ]] || readonly CORE_MSG_VERSION="0.1.0"

# Resolve whether color should be enabled for a given file descriptor.
# Priority: FORCE_COLOR=1 > NO_COLOR (non-empty) > interactive TTY check.
_msg_use_color() {
	local fd="$1"
	[[ "${FORCE_COLOR:-0}" == "1" ]] && return 0
	[[ -n "${NO_COLOR:-}" ]] && return 1
	[[ -t "$fd" ]]
}

# Resolve theme: explicit MSG_THEME ("light" or "dark"), falling back to
# COLORFGBG background index (7 or >=9 indicates a light background), then "dark".
_MSG_THEME="${MSG_THEME:-}"
if [[ -z "$_MSG_THEME" && -n "${COLORFGBG:-}" ]]; then
	case "${COLORFGBG##*;}" in
		7|9|10|11|12|13|14|15) _MSG_THEME="light" ;;
		*)                     _MSG_THEME="dark" ;;
	esac
fi
: "${_MSG_THEME:=dark}"

# Define stderr colors (fd 2)
if _msg_use_color 2; then
	case "$_MSG_THEME" in
		light)
			[[ -v _C_ERR ]]   || readonly _C_ERR=$'\033[1;31m'
			[[ -v _C_WARN ]]  || readonly _C_WARN=$'\033[35m'
			[[ -v _C_INFO ]]  || readonly _C_INFO=$'\033[34m'
			[[ -v _C_DEBUG ]] || readonly _C_DEBUG=$'\033[90m'
			[[ -v _C_CMD ]]   || readonly _C_CMD=$'\033[1;34m'
			[[ -v _C_RESET ]] || readonly _C_RESET=$'\033[0m'
			;;
		dark|*)
			[[ -v _C_ERR ]]   || readonly _C_ERR=$'\033[1;31m'
			[[ -v _C_WARN ]]  || readonly _C_WARN=$'\033[33m'
			[[ -v _C_INFO ]]  || readonly _C_INFO=$'\033[32m'
			[[ -v _C_DEBUG ]] || readonly _C_DEBUG=$'\033[36m'
			[[ -v _C_CMD ]]   || readonly _C_CMD=$'\033[1;32m'
			[[ -v _C_RESET ]] || readonly _C_RESET=$'\033[0m'
			;;
	esac
else
	[[ -v _C_ERR ]]   || readonly _C_ERR=''
	[[ -v _C_WARN ]]  || readonly _C_WARN=''
	[[ -v _C_INFO ]]  || readonly _C_INFO=''
	[[ -v _C_DEBUG ]] || readonly _C_DEBUG=''
	[[ -v _C_CMD ]]   || readonly _C_CMD=''
	[[ -v _C_RESET ]] || readonly _C_RESET=''
fi

# Define stdout colors (fd 1) separately for msg_usage
if _msg_use_color 1; then
	case "$_MSG_THEME" in
		light)
			[[ -v _C_USAGE ]]       || readonly _C_USAGE=$'\033[34m'
			[[ -v _C_USAGE_RESET ]] || readonly _C_USAGE_RESET=$'\033[0m'
			;;
		dark|*)
			[[ -v _C_USAGE ]]       || readonly _C_USAGE=$'\033[32m'
			[[ -v _C_USAGE_RESET ]] || readonly _C_USAGE_RESET=$'\033[0m'
			;;
	esac
else
	[[ -v _C_USAGE ]]       || readonly _C_USAGE=''
	[[ -v _C_USAGE_RESET ]] || readonly _C_USAGE_RESET=''
fi

unset _MSG_THEME

# Subshell-free formatter: sets _MSG_OUT to "$1 [highlight]$2[reset] $3..."
_msg_fmt() {
	local c_on="$1" c_off="$2" p1="${3:-}" p2="${4:-}" p3="${*:5}"
	_MSG_OUT="$p1"
	[[ -n "$p2" ]] && _MSG_OUT+=" ${c_on}${p2}${c_off}"
	[[ -n "$p3" ]] && _MSG_OUT+=" ${p3}"
	return 0
}

# @description Print a fatal error message to stderr and terminate the process.
#
# @example
#   msg_fatal "Config file missing:" "/etc/app.conf"
#   msg_fatal -e 91 "Write failed:" "$target_file"
#
# @arg $1 string Optional `-e <0-255>` exit code flag, or the primary message prefix.
# @arg $2 string Highlighted message token (or exit code if `$1` is `-e`).
# @arg $@ string Additional trailing message tokens.
#
# @stderr Formatted `FATAL:` diagnostic line.
# @exitcode 1 Default exit status when `-e` is omitted or invalid.
# @exitcode 0-255 Custom exit status when specified via `-e <code>`.
msg_fatal() {
	local code=1
	if [[ "${1:-}" == "-e" ]]; then
		local raw_code="${2:-}"
		shift $(( $# >= 2 ? 2 : $# ))
		if [[ "$raw_code" =~ ^[0-9]+$ ]] && (( raw_code >= 0 && raw_code <= 255 )); then
			code="$raw_code"
		else
			msg_warn "Invalid exit code for msg_fatal:" "${raw_code:-<empty>}" "(defaulting to 1)"
		fi
	fi
	_msg_fmt "$_C_ERR" "$_C_RESET" "$@"
	printf '%sFATAL:%s %s\n' "$_C_ERR" "$_C_RESET" "$_MSG_OUT" >&2
	exit "$code"
}

# @description Print a recoverable error message to stderr without exiting.
#
# @example
#   msg_error "Invalid port:" "$port"
#
# @arg $1 string Primary message prefix.
# @arg $2 string Optional highlighted message token.
# @arg $@ string Additional trailing message tokens.
#
# @stderr Formatted `ERROR:` diagnostic line.
# @exitcode 0 Always succeeds.
msg_error() {
	_msg_fmt "$_C_ERR" "$_C_RESET" "$@"
	printf '%sERROR:%s %s\n' "$_C_ERR" "$_C_RESET" "$_MSG_OUT" >&2
}

# @description Print a warning message to stderr.
#
# @example
#   msg_warn "Using fallback directory:" "/tmp"
#
# @arg $1 string Primary message prefix.
# @arg $2 string Optional highlighted message token.
# @arg $@ string Additional trailing message tokens.
#
# @stderr Formatted `WARN:` diagnostic line.
# @exitcode 0 Always succeeds.
msg_warn() {
	_msg_fmt "$_C_WARN" "$_C_RESET" "$@"
	printf '%sWARN:%s  %s\n' "$_C_WARN" "$_C_RESET" "$_MSG_OUT" >&2
}

# @description Print an informational message to stderr.
#
# @example
#   msg_info "Starting service" "v1.0"
#
# @arg $1 string Primary message prefix.
# @arg $2 string Optional highlighted message token.
# @arg $@ string Additional trailing message tokens.
#
# @stderr Formatted `INFO:` diagnostic line.
# @exitcode 0 Always succeeds.
msg_info() {
	_msg_fmt "$_C_INFO" "$_C_RESET" "$@"
	printf 'INFO:  %s\n' "$_MSG_OUT" >&2
}

# @description Print a debug message to stderr when `DEBUG=1` is set.
#
# @example
#   DEBUG=1 msg_debug "Resolved path:" "$target"
#
# @arg $1 string Primary message prefix.
# @arg $2 string Optional highlighted message token.
# @arg $@ string Additional trailing message tokens.
#
# @stderr Formatted `DEBUG:` diagnostic line when `DEBUG=1`.
# @exitcode 0 Always succeeds.
msg_debug() {
	[[ "${DEBUG:-0}" == "1" ]] || return 0
	_msg_fmt "$_C_DEBUG" "$_C_RESET" "$@"
	printf 'DEBUG: %s\n' "$_MSG_OUT" >&2
}

# @description Print a command execution trace line to stderr.
#
# @example
#   msg_cmd "ffmpeg" -i input.wav output.flac
#
# @arg $1 string Command or binary name (highlighted).
# @arg $@ string Command arguments.
#
# @stderr Formatted `CMD:` trace line.
# @exitcode 0 Always succeeds.
msg_cmd() {
	local p1="${1:-}" p2="${*:2}"
	if [[ -n "$p2" ]]; then
		printf 'CMD:   %s%s%s %s\n' "$_C_CMD" "$p1" "$_C_RESET" "$p2" >&2
	else
		printf 'CMD:   %s%s%s\n' "$_C_CMD" "$p1" "$_C_RESET" >&2
	fi
}

# @description Print a formatted command usage line to stdout.
#
# @example
#   msg_usage "Usage:" "$APP_NAME" "{start|stop}"
#
# @arg $1 string Leading label (e.g., `Usage:`).
# @arg $2 string Highlighted program or command name.
# @arg $@ string Syntax specification tokens.
#
# @stdout Formatted usage string (colored when stdout is a TTY).
# @exitcode 0 Always succeeds.
msg_usage() {
	_msg_fmt "$_C_USAGE" "$_C_USAGE_RESET" "$@"
	printf '%s\n' "$_MSG_OUT"
}

# @description Print plain text to stdout without ANSI prefixes.
#
# @example
#   msg_text "Operation completed."
#
# @arg $@ string Text tokens joined by spaces (or one line per argument if using `"$@"`).
#
# @stdout Plain text line.
# @exitcode 0 Always succeeds.
msg_text() {
	printf '%s\n' "$*"
}

