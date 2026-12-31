# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/audio.bash
# @version 0.1.0
# @brief Carla MIDI control, PipeWire sink routing, and shared tmpfs audio state.
# @description
# Provides zero-subshell hardware device lookup (`dev2idx`), PipeWire/qpwgraph
# sink routing (`select_hw_sink`), and atomic tmpfs-backed state getters/setters
# for volume, stereo pan, mute, compressor1, and LSP A/B Tester channel selection.
#
# Supports injectable outbound transport hooks (`AUDIO_MIDI_SEND_FN` and
# `AUDIO_OSC_SEND_FN`) so long-lived daemons like `fob` can dispatch MIDI/OSC
# through a persistent worker without per-event process forks.

libsh guard && return 0
[[ -v AUDIO_AUDIO_VERSION ]] || readonly AUDIO_AUDIO_VERSION="0.1.0"

libsh source core/msg audio/pw audio/scale

# NOTE: In Carla, MIDI Channel 1 (0xB0) is the default MIDI Control Channel on every newly added plugin unless you explicitly change it in each plugin's Edit tab! TODO: add this to, or create an appropriate new, documentation file for these various nuances to be noted for users and/or developers.

# We define HOST_PORT so any caller sourcing audio/audio without defining HOST_PORT never hits an unbound variable error:
: "${HOST_PORT:=Midi Through}"

# Hardware device registry & O(1) lookup map
declare -ga dev_names=( "USB_DAC" "DELL_Speakerphone" "Built-in_audio" "NuraPhones" )

declare -gA dev_idx=()
for _audio_i in "${!dev_names[@]}"; do
	dev_idx["${dev_names[$_audio_i]}"]=$_audio_i
done
unset _audio_i

declare -ga dev2qpw=(
	"$HOME/etc/qpwgraph/carla+USB-DAC-analog.qpwgraph"
	"$HOME/etc/qpwgraph/carla+DELL_Speakerphone-analog.qpwgraph"
	"$HOME/etc/qpwgraph/carla+Built-in_audio-Duplex.qpwgraph"
	"$HOME/etc/qpwgraph/carla+NuraPhones.qpwgraph"
)

# shellcheck disable=SC2034
declare -ga dev2alsa=(
	"alsa_output.usb-262a_USB_HIFI_Audio-01.analog-stereo"
	"alsa_output.usb-DELL_Dell_Speakerphone_SP3022_0-02.analog-stereo"
	"alsa_output.pci-0000_00_1f.3.analog-stereo"
	"bluez_output.F4_0E_11_72_25_42.1"
)

# shellcheck disable=SC2034
declare -ga dev2name=(
	"USB HIFI Audio"
	"Dell Speakerphone SP3022"
	"Built-in Audio"
	"nuraphone 359 [LE]"
)

declare -ga dev2channel=( "2" "2" "2" "2" )

# Resolve device name to array index (zero subshells)
dev2idx() {
	local -n _dev2idx_out="$1"
	local _ad2_target="${2:-}"

	if [[ -n "$_ad2_target" && -v dev_idx[$_ad2_target] ]]; then
		_dev2idx_out=${dev_idx[$_ad2_target]}
		return 0
	fi

	msg_error "audio/audio dev2idx(): Audio hardware device" "'$_ad2_target'" "not found; valid names: ${dev_names[*]}"
	return 2
}

apply_graph() {
	qpwgraph -a -m "$1" >/dev/null 2>&1 &
}

get_sink_id() {
	local pat="$1"
	wpctl status | awk -v pat="$pat" '
		/├─ Sinks:/ { in_sinks=1; next }
		/├─ Sources:|└─/ { in_sinks=0 }
		in_sinks && $0 ~ pat {
			match($0, /[0-9]+/)
			print substr($0, RSTART, RLENGTH)
			exit
		}
	'
}

route_carla_to() {
	local sink_pattern="$1"
	local target_id=""

	target_id="$(get_sink_id "$sink_pattern")"
	if [[ -z "$target_id" ]]; then
		msg_warn "audio/audio route_carla_to(): Audio sink matching" "'$sink_pattern'" "not found"
		return 1
	fi

	wpctl set-default "$target_id"

	local src="" dst=""
	pw-link -l | awk '
		/^[^[:space:]]/ { src = ($0 ~ /^Carla:audio-out/ ? $0 : ""); next }
		/^[[:space:]]*\|-> / && src != "" { print src, $2 }
	' | while read -r src dst; do
		pw-link -d "$src" "$dst" 2>/dev/null || true
	done
}

select_hw_sink() {
	local target="${1:-}" idx=0
	dev2idx idx "$target" || return $?
	apply_graph "${dev2qpw[$idx]}"
	set_abx_channel "${dev2channel[$idx]}"
}

_CARLA_SINK_ID=""
_CACHED_VOL=""

# Dispatch MIDI hex bytes to <port>, using AUDIO_MIDI_SEND_FN hook if registered
_audio_midi_send() {
	local port="$1" hex="$2"
	if [[ -n "${AUDIO_MIDI_SEND_FN:-}" ]] && declare -F "$AUDIO_MIDI_SEND_FN" >/dev/null; then
		"$AUDIO_MIDI_SEND_FN" "$port" "$hex"
		return $?
	fi
	aseqsend -p "$port" "$hex" 2>/dev/null
}

# Dispatch OSC message, using AUDIO_OSC_SEND_FN hook if registered
_audio_osc_send() {
	local url="$1" path="$2" types="${3:-}" arg="${4:-}"
	if [[ -n "${AUDIO_OSC_SEND_FN:-}" ]] && declare -F "$AUDIO_OSC_SEND_FN" >/dev/null; then
		"$AUDIO_OSC_SEND_FN" "$url" "$path" "$types" "$arg"
		return $?
	fi
	if [[ -n "$types" ]]; then
		oscsend "$url" "$path" "$types" "$arg" 2>/dev/null
	else
		oscsend "$url" "$path" 2>/dev/null
	fi
}

# Send MIDI to Carla without aborting callers running under `set -e`
_carla_midi_send() {
	_audio_midi_send "$HOST_PORT" "$1" || {
		msg_warn "audio/audio _carla_midi_send: Failed to send MIDI to" "'$HOST_PORT'"
		return 1
	}
}

# @description Parse a raw CLI/MIDI value according to a YAML parameter's domain
#   and populate `<out_norm_var>` with its normalized value (`0..1000000`).
# @arg $1 string Output variable name (`local -n`) for normalized value (`0..1000000`).
# @arg $2 string Logical parameter ID from `CFG_PARAMS` (e.g., `master.pan`).
# @arg $3 string Raw value (`0..127`, `on|off|toggle|0|1`, or enum index).
# @arg $4 integer Optional current normalized value (`0..1000000`) used for `toggle` (default: `0`).
# @exitcode 0 Normalized value stored in `<out_norm_var>`.
# @exitcode 1 Unknown parameter or invalid value for domain.
audio_parse_param_norm() {
	local -n _audio_parse_param_norm_out="$1"
	local _appn_pid="${2:-}" _appn_raw="${3:-}" _appn_cur="${4:-0}"

	# 1. Validate arguments and lookup parameter domain in CFG_PARAMS
	if [[ -z "$_appn_pid" || -z "$_appn_raw" ]]; then
		msg_warn "audio_parse_param_norm requires:" "<out_var> <param_id> <value>"
		return 1
	fi
	if [[ ! -v CFG_PARAMS["$_appn_pid"] ]]; then
		msg_warn "Unknown parameter:" "'$_appn_pid'"
		return 1
	fi

	# 2. Parse and scale raw value according to YAML parameter domain
	local _appn_dom="" _appn_pmin="" _appn_pmax="" _appn_norm=0
	IFS='|' read -r _appn_dom _appn_pmin _appn_pmax _ <<< "${CFG_PARAMS[$_appn_pid]}"
	case "$_appn_dom" in
		bool)
			case "${_appn_raw,,}" in
				1|on|true)   _appn_norm=1000000 ;;
				0|off|false) _appn_norm=0 ;;
				toggle)      _appn_norm=$(( _appn_cur >= 500000 ? 0 : 1000000 )) ;;
				*)           msg_warn "Invalid bool value for $_appn_pid:" "'$_appn_raw'"; return 1 ;;
			esac
			;;
		enum_range|enum_set)
			if [[ "$_appn_raw" =~ ^[0-9]+$ ]]; then
				scale_to_norm _appn_norm enum_range "${_appn_pmin:-0}" "${_appn_pmax:-4}" "$_appn_raw" || return 1
			else
				msg_warn "Invalid enum index for $_appn_pid:" "'$_appn_raw'"; return 1
			fi
			;;
		range|*)
			if [[ "$_appn_raw" =~ ^[0-9]+$ ]] && (( 10#$_appn_raw >= 0 && 10#$_appn_raw <= 127 )); then
				scale_to_norm _appn_norm linear 0 127 "$_appn_raw" || return 1
			else
				msg_warn "Invalid 7-bit value for $_appn_pid:" "'$_appn_raw' (expected 0..127)"; return 1
			fi
			;;
	esac

	_audio_parse_param_norm_out="$_appn_norm"
}

# @description Set default PipeWire sink mute state (`0` unmuted, `1` muted) without blocking.
# @arg $1 integer Mute bit (`0` or `1`).
# @exitcode 0 Dispatched to PipeWire.
audio_set_pipewire_mute() {
	local _muted="${1:-0}"
	wpctl set-mute @DEFAULT_AUDIO_SINK@ "$_muted" >/dev/null 2>&1 &
	if (( ${carla_connected:-1} == 1 )); then
		if [[ -z "${_CARLA_SINK_ID:-}" ]]; then
			get_carla_sink_id _CARLA_SINK_ID || true
		fi
		if [[ -n "${_CARLA_SINK_ID:-}" ]]; then
			wpctl set-mute "$_CARLA_SINK_ID" "$_muted" >/dev/null 2>&1 &
		fi
	fi
	return 0
}
