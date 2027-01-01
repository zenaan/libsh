# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/ctrl/faderport_v1.bash
# @version 0.1.0
# @brief Multi-instance PreSonus FaderPort Classic V1 hardware driver.
# @description
#   Pure hardware abstraction layer for one or more PreSonus FaderPort Classic V1
#   control surfaces (`dev_id` = `fp1`, `fp2`, ...). Translates raw `aseqdump`
#   MIDI streams into normalized semantic control events (`fader`, `fader_touch`,
#   `pan_encoder`, `btn_*`) and renders LED / 10-bit motorized fader feedback.
#
#   Contains zero host (Carla/PipeWire) coupling and zero state persistence policy.

libsh guard && return 0
[[ -v AUDIO_CTRL_FADERPORT_V1_VERSION ]] || readonly AUDIO_CTRL_FADERPORT_V1_VERSION="0.1.0"

libsh source core/msg

# Optional transport hook injected by daemon (falls back to `aseqsend`)
: "${AUDIO_MIDI_SEND_FN:=}"

# Per-instance hardware state keyed by <dev_id> (e.g., "fp1", "fp2")
declare -gA _fp_port=()          # dev_id -> ALSA port name/addr (e.g. "FaderPort")
declare -gA _fp_touched=()       # dev_id -> 0 | 1
declare -gA _fp_msb=()           # dev_id -> 0..7 (10-bit fader MSB latch)
declare -gA _fp_hui_warned=()    # dev_id -> 0 | 1
declare -gA _fp_led_cache=()     # "${dev_id}:${note}" -> 0 | 1
declare -gA _fp_last_norm=()     # dev_id -> last commanded motor position (0..1000000)

# Raw hardware note number -> semantic control ID
declare -gA _fp_note_to_ctrl=(
	[0]="btn_user"   [1]="btn_punch"  [2]="btn_shift"  [3]="btn_rew"
	[4]="btn_ffwd"   [5]="btn_stop"   [6]="btn_play"   [7]="btn_rec"
	[8]="btn_touch"  [9]="btn_write"  [10]="btn_read"  [11]="btn_mix"
	[12]="btn_proj"  [13]="btn_trns"  [14]="btn_undo"  [15]="btn_loop"
	[16]="btn_arm"   [17]="btn_solo"   [18]="btn_mute"  [19]="btn_prev"
	[20]="btn_bank"  [21]="btn_next"   [22]="btn_output" [23]="btn_off"
)

# Semantic control ID -> raw hardware note number (for LED feedback)
declare -gA _fp_ctrl_to_note=()
for _fp_n in "${!_fp_note_to_ctrl[@]}"; do
	_fp_ctrl_to_note["${_fp_note_to_ctrl[$_fp_n]}"]="$_fp_n"
done
unset _fp_n

# Human-readable labels for diagnostics/discovery
# shellcheck disable=SC2034
declare -gA _fp_ctrl_labels=(
	[btn_user]="Transport User (Next)"
	[btn_punch]="Transport Punch (Prev)"
	[btn_shift]="Transport Shift"
	[btn_rew]="RTZ Start Rewind (<<)"
	[btn_ffwd]="RTZ End Fast Fwd (>>)"
	[btn_stop]="RTZ Stop ([])"
	[btn_play]="Play (>)"
	[btn_rec]="Record (O)"
	[btn_touch]="Fader Mode Touch"
	[btn_write]="Fader Mode Write"
	[btn_read]="Fader Mode Read"
	[btn_mix]="Window View Mix"
	[btn_proj]="Window View Proj"
	[btn_trns]="Window View Trns"
	[btn_undo]="Window View Undo(Redo)"
	[btn_loop]="Transport Loop (Mark)"
	[btn_arm]="Rec"
	[btn_solo]="Solo"
	[btn_mute]="Mute"
	[btn_prev]="Channel Select <"
	[btn_bank]="Channel Select Bank"
	[btn_next]="Channel Select >"
	[btn_output]="Channel Select Output"
	[btn_off]="Fader Mode Off"
	[fader]="Motorized Fader (10-bit)"
	[fader_touch]="Fader Cap Touch Sensor"
	[pan_encoder]="Rotary Pan Encoder"
)

_fp_midi_send() {
	local port="$1" hex="$2"
	if [[ -n "${AUDIO_MIDI_SEND_FN:-}" ]] && declare -F "$AUDIO_MIDI_SEND_FN" >/dev/null; then
		"$AUDIO_MIDI_SEND_FN" "$port" "$hex"
		return $?
	fi
	aseqsend -p "$port" "$hex" 2>/dev/null
}

# @description Default normalized control event callback (overridden by the upper-layer daemon router).
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @arg $2 string Semantic control ID (`fader`, `fader_touch`, `pan_encoder`, `btn_*`).
# @arg $3 string Event mode (`abs`, `rel`, `gate`, `btn`).
# @arg $4 int Normalized value (`0..1000000` for `abs`, `-1|1` for `rel`, `0|1` for `gate`/`btn`).
# @exitcode 0 Always succeeds.
fob_on_ctrl_event() {
	(( ${DEBUG:-0} > 0 )) && msg_debug "[CTRL EVENT]" "$*"
	return 0
}

# @description Register and bind an ALSA MIDI port name or client:port address to a surface instance ID.
#
# @example
#   ctrl_fp_bind_port "fp1" "FaderPort"
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @arg $2 string ALSA sequencer port name or address.
# @exitcode 0 Always succeeds.
ctrl_fp_bind_port() {
	local dev_id="$1" port="$2"
	_fp_port["$dev_id"]="$port"
}

# @description Keep PipeWire's USB-MIDI OUT stream awake for `<dev_id>` by linking `Midi Through Port-0` to its playback port.
#   Required so FaderPort LEDs, motor fader, and Native Mode SysEx initialization work reliably
#   whether Carla (host) is open or closed:
#   - On cold USB power-up, the PreSonus FaderPort Classic V1 boots into HUI mode (`Write` LED lit)
#     and ignores button/fader/pan events (emitting only CC 15 / CC 47 capacitive touch) until it
#     receives the Native Mode wake-up sequence (`91 00 64` + SysEx `F0 00 01 06 02 01 01 F7`).
#   - Under PipeWire, `Midi-Bridge:FaderPort MIDI 1 (playback)` leaves the underlying `snd-usb-audio`
#     USB-MIDI OUT URB stream closed (silently dropping outbound ALSA sequencer traffic) until at
#     least one PipeWire MIDI capture port is linked to it.
#   - PipeWire's `Midi-Bridge` ignores ALSA ports tagged `PORT_TYPE_APPLICATION`, so `fob-bridge.py`
#     exposes a silent `PORT_TYPE_MIDI_GENERIC` port (`fob-keepalive`) whose link keeps the USB-MIDI
#     OUT endpoint open continuously without leaked Carla CCs or kernel modprobe tweaks.
#   - Note: holding `Stop` ~2s -> `Output` enters Ableton LIVE/MCU mode (different note numbers);
#     holding `Stop` ~2s -> `Undo` exits back to normal mode.
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @exitcode 0 Always succeeds.
ctrl_fp_keepalive_usb_out() {
	local dev_id="$1"
	local port="${_fp_port[$dev_id]:-}"
	[[ -n "$port" ]] || return 0
	command -v pw-link >/dev/null 2>&1 || return 0

	local line="" ctrl_in=""
	while IFS= read -r line; do
		if [[ "$line" == *"$port"* && "$line" == *"(playback)"* ]]; then
			ctrl_in="$line"
			break
		fi
	done < <(pw-link -i 2>/dev/null)

	if [[ -n "$ctrl_in" ]]; then
		pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "$ctrl_in" 2>/dev/null || true
	fi
	return 0
}

# @description Wake up the FaderPort Classic V1 Native Mode ADC (`91 00 64` + SysEx handshake) and clear all 24 LEDs.
#
# @example
#   ctrl_fp_init "fp1"
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @stderr Error diagnostic if the bound ALSA port cannot be reached.
# @exitcode 0 Native Mode initialized and LED cache cleared.
# @exitcode 1 Unbound instance ID or MIDI send failure.
ctrl_fp_init() {
	local dev_id="$1"
	local port="${_fp_port[$dev_id]:-}"
	[[ -n "$port" ]] || return 1

	ctrl_fp_keepalive_usb_out "$dev_id"

	if ! _fp_midi_send "$port" "91 00 64 F0 00 01 06 02 01 01 F7 \
		A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 \
		A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 \
		A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00" 2>/dev/null; then
		msg_error "PreSonus FaderPort ($dev_id) not found on" "'$port'"
		return 1
	fi

	_fp_touched["$dev_id"]=0
	_fp_msb["$dev_id"]=0
	_fp_hui_warned["$dev_id"]=0
	_fp_last_norm["$dev_id"]=-1

	local n=0
	for n in {0..23}; do
		_fp_led_cache["${dev_id}:${n}"]=0
	done
	return 0
}

# @description Reset ephemeral hardware latches (`_fp_touched`, `_fp_msb`, `_fp_hui_warned`) on USB disconnect.
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @exitcode 0 Always succeeds.
ctrl_fp_reset() {
	local dev_id="$1"
	_fp_touched["$dev_id"]=0
	_fp_msb["$dev_id"]=0
	_fp_hui_warned["$dev_id"]=0
	_fp_last_norm["$dev_id"]=-1

	if [[ -n "${out_wfd:-}" ]]; then
		{ printf 'RESET\n' >&"$out_wfd"; } 2>/dev/null || true
	fi
}

# @description Put <dev_id> into low-power/dark state prior to system suspend.
#   Note: PreSonus FaderPort Classic V1 lacks a dedicated SysEx sleep command, so
#   suspend clears all 24 LEDs and invalidates `_fp_led_cache` for clean resume.
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @exitcode 0 Always succeeds.
ctrl_fp_suspend() {
	local dev_id="$1"
	local port="${_fp_port[$dev_id]:-}"
	[[ -n "$port" ]] || return 0

	local _off_hex="A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 \
A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 \
A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00"

	# Force synchronous MIDI flush during suspend so LEDs turn off before kernel sleep
	AUDIO_SYNC_MIDI=1 _fp_midi_send "$port" "$_off_hex" 2>/dev/null || true

	local n=0
	for n in {0..23}; do
		_fp_led_cache["${dev_id}:${n}"]=0
	done
	_fp_touched["$dev_id"]=0
	_fp_msb["$dev_id"]=0
	return 0
}

# @description Re-initialize <dev_id> after system resume if the hardware is still attached.
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @exitcode 0 Surface awake and Native Mode re-initialized (or cleanly skipped if unplugged).
ctrl_fp_resume() {
	local dev_id="$1"
	local port="${_fp_port[$dev_id]:-}"
	[[ -n "$port" ]] || return 0

	# Check whether the ALSA port is still attached after wake-up
	if ! aseqdump -l 2>/dev/null | grep -Fq "$port"; then
		msg_warn "Surface ($dev_id) not attached on resume:" "'$port' (waiting for reconnect...)"
		return 0
	fi

	ctrl_fp_init "$dev_id"
}

# @description Set a raw FaderPort note LED (`0..23`) with per-bank bit-order reversal and duplicate-write suppression.
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @arg $2 int Raw note number (`0..23`).
# @arg $3 int LED state (`1` = on, `0` = off; defaults to `0`).
# @stderr Warning if MIDI write fails.
# @exitcode 0 Always succeeds.
ctrl_fp_set_led_note() {
	local dev_id="$1" note="$2" on="${3:-0}"
	local port="${_fp_port[$dev_id]:-}"
	[[ -z "$port" || -z "$note" || "$note" == *[!0-9]* ]] && return 0
	(( note > 23 )) && return 0

	(( on = on ? 1 : 0 )) || true
	local cache_key="${dev_id}:${note}"
	[[ "${_fp_led_cache[$cache_key]:-}" == "$on" ]] && return 0

	# FaderPort Classic V1 reverses bit order within each 8-LED bank
	local led_note=$(( (note & ~7) + (7 - (note & 7)) ))
	local note_hex="" state_hex=""
	printf -v note_hex "%02X" "$led_note"
	printf -v state_hex "%02X" "$on"

	if _fp_midi_send "$port" "A0 $note_hex $state_hex"; then
		_fp_led_cache["$cache_key"]=$on
	else
		msg_warn "ctrl_fp_set_led_note failed ($dev_id note=$note)" "'$port'"
	fi
}

# @description Convert a normalized `[0..1000000]` micro-unit value into FaderPort 10-bit motor fader MIDI hex bytes (`B0 00 <msb> B0 20 <lsb>`).
#
# @example
#   ctrl_fp_norm_to_fader_hex hex_bytes 500000
#
# @arg $1 string Name of the caller variable (`local -n`) to populate with MIDI hex bytes.
# @arg $2 int Normalized value in `[0..1000000]` (clamped if out of range).
# @exitcode 0 Always succeeds.
ctrl_fp_norm_to_fader_hex() {
	local -n _ctrl_fp_out_hex="$1"
	local _fpn_norm="${2:-0}"
	#[[ "$_fpn_norm" =~ ^-?[0-9]+$ ]] || _fpn_norm=0  # this is a fast path, ONLY use this for bug finding!
	(( _fpn_norm < 0 )) && _fpn_norm=0
	(( _fpn_norm > 1000000 )) && _fpn_norm=1000000

	local _fpn_val10=$(( (_fpn_norm + 500) / 1000 ))
	(( _fpn_val10 > 1000 )) && _fpn_val10=1000

	local _fpn_msb=$(( (_fpn_val10 >> 7) & 0x07 ))
	local _fpn_lsb=$(( _fpn_val10 & 0x7F ))
	printf -v _ctrl_fp_out_hex "B0 00 %02X B0 20 %02X" "$_fpn_msb" "$_fpn_lsb"
}

# @description Render upper-layer state feedback onto `<dev_id>` (moves motor fader when untouched, or toggles button LEDs).
#
# @example
#   ctrl_fp_feedback "fp1" "fader" 750000
#   ctrl_fp_feedback "fp1" "btn_mute" 1
#
# @arg $1 string Surface device instance ID (e.g. `fp1`).
# @arg $2 string Semantic control ID (`fader` or `btn_*`).
# @arg $3 int Normalized value (`0..1000000` for `fader`; `>0` = on, `0` = off for buttons).
# @exitcode 0 Always succeeds.
ctrl_fp_feedback() {
	local dev_id="$1" ctrl_id="$2" norm_val="$3"
	local port="${_fp_port[$dev_id]:-}"
	[[ -n "$port" ]] || return 0

	if [[ "$ctrl_id" == "fader" ]]; then
		(( ${_fp_touched[$dev_id]:-0} )) && return 0
		local hex=""
		ctrl_fp_norm_to_fader_hex hex "$norm_val"

		# FaderPort Classic V1 motor timeout quirk: single-step jumps > 50% travel
		# stop ~5-20% short unless given a two-pulse drive (midpoint + target).
		local prev="${_fp_last_norm[$dev_id]:--1}"
		local delta=0
		if (( prev >= 0 )); then
			delta=$(( norm_val - prev ))
			(( delta < 0 )) && delta=$(( -delta ))
		fi

		if (( prev < 0 || delta > 500000 )); then
			local mid=$(( prev >= 0 ? (prev + norm_val) / 2 : norm_val ))
			local mid_hex=""
			ctrl_fp_norm_to_fader_hex mid_hex "$mid"
			_fp_midi_send "$port" "$mid_hex $hex" || true
		else
			_fp_midi_send "$port" "$hex" || true
		fi

		_fp_last_norm["$dev_id"]="$norm_val"
		return 0
	fi

	local note_num="${_fp_ctrl_to_note[$ctrl_id]:-}"
	if [[ -n "$note_num" ]]; then
		local state=$(( norm_val > 0 ? 1 : 0 ))
		ctrl_fp_set_led_note "$dev_id" "$note_num" "$state"
		return 0
	fi
}

# @description Parse one raw `aseqdump` MIDI line for `<dev_id>` and dispatch normalized events to `fob_on_ctrl_event`.
#
# @example
#   ctrl_fp_parse "fp1" "$aseqdump_line"
#
# @arg $1 string Surface instance ID (e.g. `fp1`).
# @arg $2 string Raw line read from `aseqdump`.
# @stderr Warning if the unit is in HUI boot mode or emits an unmapped note.
# @exitcode 0 Always succeeds.
ctrl_fp_parse() {
	local dev_id="$1" payload="$2"
	local _src="" ev="" sub="" _ch="" _k1="" arg1="" _k2="" arg2=""

	read -r _src ev sub _ch _k1 arg1 _k2 arg2 <<< "$payload"
	(( ${DEBUG:-0} > 0 )) && msg_debug "[CTRL:$dev_id -> FOB]" "$_src | $ev | $sub | $arg1 | $arg2"

	# 0. Detect HUI boot mode (CC 15 / CC 47) before Native Mode wake-up completes
	if [[ "$ev" == "Control" && "$sub" == "change" && ( "$arg1" == "15," || "$arg1" == "47," ) ]]; then
		if (( ${_fp_hui_warned[$dev_id]:-0} == 0 )); then
			_fp_hui_warned["$dev_id"]=1
			msg_warn "FaderPort ($dev_id) is in HUI boot mode:" "waiting for PipeWire USB-MIDI link (or hold Stop ~2s -> Undo to reset)"
		fi
		return 0
	fi

	# 1. Capacitive touch on fader cap (Polyphonic aftertouch note 127, or fallback Note 104)
	if [[ ( "$ev" == "Polyphonic" && "$sub" == "aftertouch" && "$arg1" == "127," ) || ( "$ev" == "Note" && "$arg1" == "104," ) ]]; then
		if [[ "$sub" != "off" && "${arg2:-0}" =~ ^[0-9]+$ ]] && (( arg2 > 0 )); then
			_fp_touched["$dev_id"]=1
		else
			_fp_touched["$dev_id"]=0
		fi
		fob_on_ctrl_event "$dev_id" "fader_touch" "gate" "${_fp_touched[$dev_id]}"
		return 0
	fi

	# 2. 10-bit fader movement (only emitted while touched; normalized to 0..1000000)
	if [[ "$ev" == "Control" && "$sub" == "change" ]]; then
		if [[ "$arg1" == "0," && "${arg2:-}" =~ ^[0-9]+$ ]]; then
			_fp_msb["$dev_id"]="$arg2"
		elif [[ "$arg1" == "32," && "${arg2:-}" =~ ^[0-9]+$ ]]; then
			(( ${_fp_touched[$dev_id]:-0} == 0 )) && return 0
			local msb="${_fp_msb[$dev_id]:-0}"
			local val10=$(( (msb << 3) | (arg2 >> 4) ))
			(( val10 > 1000 )) && val10=1000
			local norm=$(( val10 * 1000 ))
			_fp_last_norm["$dev_id"]="$norm"
			fob_on_ctrl_event "$dev_id" "fader" "abs" "$norm"
		fi
		return 0
	fi

	# 3. Rotary "pan" encoder (Pitch bend -> -1 left / +1 right; handles `0, value N` and `0, N`)
	if [[ "$ev" == "Pitch" && "$sub" == "bend" ]]; then
		local _pb_val="${arg1:-}"
		[[ "$_k1" =~ ^-?[0-9]+$ ]] && _pb_val="$_k1"
		[[ "$_pb_val" =~ ^-?[0-9]+$ ]] || return 0
		if (( _pb_val > 0 )); then
			fob_on_ctrl_event "$dev_id" "pan_encoder" "rel" "-1"
		elif (( _pb_val < 0 )); then
			fob_on_ctrl_event "$dev_id" "pan_encoder" "rel" "1"
		fi
		return 0
	fi

	# 4. Physical buttons (Polyphonic aftertouch or Note on/off)
	local note_num="" state=0
	if [[ "$ev" == "Polyphonic" && "$sub" == "aftertouch" ]]; then
		note_num="${arg1%,}"
		[[ "$note_num" =~ ^[0-9]+$ ]] || return 0
		(( ${arg2:-0} > 0 )) && state=1
	elif [[ "$ev" == "Note" && ( "$sub" == "on" || "$sub" == "off" ) ]]; then
		note_num="${arg1%,}"
		[[ "$note_num" =~ ^[0-9]+$ ]] || return 0
		[[ "$sub" == "on" ]] && (( ${arg2:-0} > 0 )) && state=1
	else
		return 0
	fi

	local ctrl_id="${_fp_note_to_ctrl[$note_num]:-}"
	if [[ -z "$ctrl_id" ]]; then
		msg_warn "Unmapped FaderPort ($dev_id) note:" "$note_num (state=$state)"
		return 0
	fi

	fob_on_ctrl_event "$dev_id" "$ctrl_id" "btn" "$state"
	return 0
}
