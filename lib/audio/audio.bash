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

libsh source core/msg shm/state audio/pw audio/scale

# Top-of-fader ceiling in dB (range on Stereo Balance: -20.0 to +20.0)
: "${MAX_DB:=6.0}"

# MIDI Through / Carla ALSA sequencer target port
: "${HOST_PORT:=Midi Through}"

export CARLA_SINK="carla-virtual-sink"

# Optional transport hooks overridden by persistent daemons (e.g. bin/fob)
: "${AUDIO_MIDI_SEND_FN:=}"
: "${AUDIO_OSC_SEND_FN:=}"

# --- Defaults
DEFAULT_VOLUME=50
PAN_VAL_CENTER=64
DEFAULT_PAN=$PAN_VAL_CENTER
: "${PAN_STEP:=1}"
DEFAULT_MUTE=0
DEFAULT_COMP1=1
DEFAULT_CHANNEL1=2
DEFAULT_CHANNEL2=1

# --- Shared tmpfs state files (persist across short-lived CLI invocations)
STATE_FILE_PREFIX="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-audio"
PAN_STATE_FILE="${STATE_FILE_PREFIX}-pan_val"
MUTE_STATE_FILE="${STATE_FILE_PREFIX}-mute_state"
COMP1_STATE_FILE="${STATE_FILE_PREFIX}-compressor1_state"
VOLUME_STATE_FILE="${STATE_FILE_PREFIX}-volume_val"
CHANNEL_STATE_FILE="${STATE_FILE_PREFIX}-channel_state"
export FADER_TOUCH_LOCK="${STATE_FILE_PREFIX}-fader_touched"

# Convert MAX_DB (-20.0 .. +20.0) into a 0..127 MIDI CC ceiling (where 0 dB = 64)
# This is the calculation for manipulating LSP SBC plugin's Trim parameter:
#MAX_CC=$(awk -v db="$MAX_DB" 'BEGIN {
#	val = int(((db + 20.0) / 40.0) * 127 + 0.5)
#	if (val < 0) val = 0
#	if (val > 127) val = 127
#	print val
#}')
# Alternative, for carla host Master Volume:
MAX_CC=127

# Carla plugin MIDI channels (B0 = Ch 1 .. B7 = Ch 8) & CCs
# shellcheck disable=SC2034
{
	CARLA_MCH_ABX=B1
	CARLA_MCH_EQ=B2
	CARLA_MCH_COMP1=B3
	CARLA_MCH_BASS=B4
	CARLA_MCH_EXCITE=B5
	CARLA_MCH_STEREO=B6
	CARLA_MCH_COMP2=B7
	CARLA_MCH_MASTER_VOL=B6 # MIDI uses hex 0 for 1, so 6 is decimal MIDI Control Channel 7
	CARLA_CC_MASTER_VOL=07 # CC7 = carla host rack volume
	#CARLA_CC_MASTER_VOL=50 # LSP SBC plugin trim
}
# NOTE: In Carla, MIDI Channel 1 (0xB0) is the default MIDI Control Channel on every newly added plugin unless you explicitly change it in each plugin's Edit tab! TODO: add this to, or create an appropriate new, documentation file for these various nuances to be noted for users and/or developers.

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

# LSP A/B Tester x4 Stereo channel names (lazy-loaded from active .carxp preset)
declare -ga abx_channel_names=("Mute" "Channel 1" "Channel 2" "Channel 3" "Channel 4")
_ABX_NAMES_LOADED=0

load_abx_channel_names() {
	local desktop_file="$HOME/.local/share/applications/carla.desktop"
	abx_channel_names=("Mute" "Channel 1" "Channel 2" "Channel 3" "Channel 4")
	_ABX_NAMES_LOADED=1
	[[ -r "$desktop_file" ]] || return 0

	local carxp_file=""
	carxp_file="$(grep -oP '^Exec=.*?(?:[[:space:]]|["'\''])\K[^"'\''[:space:]]+\.carxp' "$desktop_file" || true)"
	carxp_file="${carxp_file/#\~/$HOME}"
	[[ -r "$carxp_file" ]] || return 0

	local -a parsed=()
	mapfile -t parsed < <(python3 -c '
import sys, base64, struct, xml.etree.ElementTree as ET

tree = ET.parse(sys.argv[1])
names = ["Mute", "Channel 1", "Channel 2", "Channel 3", "Channel 4"]

for plugin in tree.findall(".//Plugin"):
    uri = plugin.findtext("./Info/URI") or ""
    if "ab_tester_x4_stereo" in uri:
        for cd in plugin.findall(".//CustomData"):
            if (cd.findtext("Key") or "").endswith("/KVT"):
                raw = base64.b64decode((cd.findtext("Value") or "").strip())
                for i in range(1, 5):
                    needle = f"/channel/{i}/name\x00".encode("utf-8")
                    idx = raw.find(needle)
                    if idx != -1:
                        pos = idx + ((len(needle) + 7) & ~7)
                        val_size, _ = struct.unpack_from("<II", raw, pos + 8)
                        label = raw[pos + 16 : pos + 16 + val_size].rstrip(b"\x00").decode("utf-8")
                        if label:
                            names[i] = label
                break
        break

print("\n".join(names))
' "$carxp_file")

	(( ${#parsed[@]} == 5 )) && abx_channel_names=("${parsed[@]}")
	return 0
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

get_abx_channel() { shm_state_get "$1" "$CHANNEL_STATE_FILE" "$DEFAULT_CHANNEL1"; }
get_compressor1() { shm_state_get "$1" "$COMP1_STATE_FILE" "$DEFAULT_COMP1"; }
get_stereo_pan()  { shm_state_get "$1" "$PAN_STATE_FILE" "$DEFAULT_PAN"; }
get_mute()        { shm_state_get "$1" "$MUTE_STATE_FILE" "$DEFAULT_MUTE"; }

get_volume() {
	shm_state_get "$1" "$VOLUME_STATE_FILE" "$DEFAULT_VOLUME" || return $?
	local -n _audio_get_volume_out="$1"
	_CACHED_VOL="$_audio_get_volume_out"
}

# No-op LED hook overridden when audio/faderport is loaded
set_led() { return 0; }

# Resolve binary toggle (on|1|off|0|toggle|init), persist state, and update LED.
# Returns: 0 = changed/init (apply audio/MIDI action), 1 = unchanged (no-op), 2 = bad input.
_step_toggle_state() {
	local -n _step_toggle_state_out="$1"
	local _asts_action="$2" _asts_file="$3" _asts_def="$4" _asts_label="$5"
	local _asts_prev=0

	shm_state_get _step_toggle_state_out "$_asts_file" "$_asts_def" || return 2
	_asts_prev="$_step_toggle_state_out"

	case "$_asts_action" in
		on|1)   _step_toggle_state_out=1 ;;
		off|0)  _step_toggle_state_out=0 ;;
		toggle) _step_toggle_state_out=$(( 1 - _step_toggle_state_out )) ;;
		init)   _asts_prev=-1 ;;
		*)      return 2 ;;
	esac
	(( _step_toggle_state_out == _asts_prev )) && return 1

	shm_state_set "$_asts_file" "$_step_toggle_state_out"
	printf '%s - %s - %s\n' "$_asts_label" "$_asts_action" "$_step_toggle_state_out"
	return 0
}

# Apply volume to host
set_volume_host() {
	local vol="${1:-$DEFAULT_VOLUME}"
	local hex=""
	(( ${carla_connected:-1} == 1 )) && {
		printf -v hex "%02X" "$vol"
		_carla_midi_send "$CARLA_MCH_MASTER_VOL $CARLA_CC_MASTER_VOL $hex" || true
	}
}

# Apply volume to FaderPort motor fader
set_volume_fader() {
	local vol="${1:-$DEFAULT_VOLUME}"
	local norm=0
	if declare -F ctrl_fp_feedback >/dev/null; then
		scale_to_norm norm linear 0 127 "$vol"
		ctrl_fp_feedback "fp1" "fader" "$norm"
	fi
}

# Volume state (0..MAX_CC, 64=0dB)
set_volume() {
	local target="${1:-}"
	local source="${2:-from_cmd}"
	local vol=0 previous=0

	if [[ "$source" == "from_ctrl" && -n "$_CACHED_VOL" ]]; then
		vol="$_CACHED_VOL"
	else
		get_volume vol || return 1
	fi

	case "$target" in
		init)
			previous=-1
			;;
		''|*[!0-9]*)
			return 1
			;;
		*)
			(( target < 0 || target > MAX_CC )) && return 1
			previous="$vol"
			vol="$target"
			;;
	esac
	(( vol == previous )) && [[ "$source" != "from_host" ]] && return 0
	_CACHED_VOL="$vol"

	shm_state_set "$VOLUME_STATE_FILE" "$vol"
	printf 'Volume - %s - %s\n' "$target" "$vol"

	[[ $source != from_host && $source != from_host_clamped ]] && { set_volume_host "$vol" || true; }
	[[ $source != from_ctrl ]] && { set_volume_fader "$vol" || true; }
	return 0
}

# Apply stereo pan to host
stereo_pan_host() {
	local pan="${1:-$DEFAULT_PAN}"
	local hex=""
	(( ${carla_connected:-1} == 1 )) && {
		printf -v hex "%02X" "$pan"
		_carla_midi_send "$CARLA_MCH_MASTER_VOL 0A $hex" || true
	}
}

# Apply stereo pan to FaderPort
stereo_pan_fader() {
	local pan="${1:-$DEFAULT_PAN}"
	local state=0
	(( pan == PAN_VAL_CENTER )) && state=1
	set_led 17 "$state"
}

# Pan state (0 left .. 127 right; 64=center)
stereo_pan() {
	local action="${1:-}"
	local source="${2:-from_cmd}"
	local pan=0 previous=0
	local step="${PAN_STEP:-1}"

	get_stereo_pan pan || return 1
	previous="$pan"

	case "$action" in
		right)      pan=$(( pan + step > 127 ? 127 : pan + step )) ;;
		left)       pan=$(( pan - step < 0 ? 0 : pan - step )) ;;
		center)     pan=$PAN_VAL_CENTER ;;
		hard-right) pan=127 ;;
		hard-left)  pan=0 ;;
		init)       previous=-1 ;;
		*)
			if [[ "$action" =~ ^[0-9]+$ ]] && (( action >= 0 && action <= 127 )); then
				pan="$action"
			else
				return 1
			fi
			;;
	esac
	(( pan == previous )) && return 0
	shm_state_set "$PAN_STATE_FILE" "$pan"
	printf 'Pan - %s - %s\n' "$action" "$pan"

	[[ $source != from_host ]] && { stereo_pan_host "$pan" || true; }
	stereo_pan_fader "$pan" || true
	return 0
}

# Apply mute
set_mute_host() {
	local muted="${1:-$DEFAULT_MUTE}"
	wpctl set-mute @DEFAULT_AUDIO_SINK@ "$muted" &
	if (( ${carla_connected:-1} == 1 )); then
		if [[ -z "$_CARLA_SINK_ID" ]]; then
			get_carla_sink_id _CARLA_SINK_ID || true
		else
			wpctl set-mute "$_CARLA_SINK_ID" "$muted" &
		fi
	fi
	return 0
}

# Apply mute to FaderPort
set_mute_fader() {
	local muted="${1:-$DEFAULT_MUTE}"
	set_led 18 "$muted"
}

# Mute state (1 = muted, 0 = unmuted)
set_mute() {
	local action="${1:-}"
	local source="${2:-from_cmd}"
	local muted=0 rc=0

	_step_toggle_state muted "$action" "$MUTE_STATE_FILE" "$DEFAULT_MUTE" "Mute" || rc=$?
	(( rc != 0 )) && return $(( rc == 1 ? 0 : 1 ))

	[[ $source != from_host ]] && { set_mute_host "$muted" || true; }
	set_mute_fader "$muted" || true
	return 0
}

# Apply compressor1 toggle
set_compressor1_host() {
	local enabled="${1:-$DEFAULT_COMP1}"
	local hex=""
	(( ${carla_connected:-1} == 1 )) && {
		(( enabled )) && hex="7F" || hex="00"
		_carla_midi_send "$CARLA_MCH_COMP1 11 $hex" || true
	}
}

# Apply compressor1 to FaderPort
set_compressor1_fader() {
	local enabled="${1:-$DEFAULT_COMP1}"
	set_led 1 "$enabled"
}

# Compressor1 state (1 = active, 0 = bypassed)
set_compressor1() {
	local action="${1:-}"
	local source="${2:-from_cmd}"
	local enabled=0 rc=0

	_step_toggle_state enabled "$action" "$COMP1_STATE_FILE" "$DEFAULT_COMP1" "Compressor1" || rc=$?
	(( rc != 0 )) && return $(( rc == 1 ? 0 : 1 ))

	[[ $source != from_host ]] && { set_compressor1_host "$enabled" || true; }
	set_compressor1_fader "$enabled" || true
	return 0
}

# Apply channel to host
set_abx_channel_host() {
	local channel="${1:-$DEFAULT_CHANNEL1}"
	local cc=0 hex=""
	(( ${carla_connected:-1} == 1 )) && {
		cc=$(( channel * 26 ))
		printf -v hex "%02X" "$cc"
		_carla_midi_send "$CARLA_MCH_ABX 10 $hex" || true
	}
}

# Apply channel to FaderPort
set_abx_channel_fader() {
	local channel="${1:-$DEFAULT_CHANNEL1}"
	set_led 22 $(( channel == DEFAULT_CHANNEL1 ))
}

# LSP A/B Tester x4 Stereo channel state (0=mute, 1..4)
set_abx_channel() {
	local action="${1:-}"
	local source="${2:-from_cmd}"
	local channel=0 previous=0

	get_abx_channel channel || return 1
	previous="$channel"

	case "$action" in
		toggle) channel=$(( channel == DEFAULT_CHANNEL2 ? DEFAULT_CHANNEL1 : DEFAULT_CHANNEL2 )) ;;
		[0-4])  channel="$action" ;;
		init)   previous=-1 ;;
		*)      return 1 ;;
	esac
	(( channel == previous )) && return 0
	shm_state_set "$CHANNEL_STATE_FILE" "$channel"

	(( _ABX_NAMES_LOADED )) || load_abx_channel_names
	printf 'LSP A/B Channel - %s - channel=%s - %s\n' "$action" "$channel" "${abx_channel_names[$channel]}"

	[[ $source != from_host ]] && { set_abx_channel_host "$channel" || true; }
	set_abx_channel_fader "$channel" || true

	(( previous != -1 )) && set_mute off "from_cmd"
	return 0
}

