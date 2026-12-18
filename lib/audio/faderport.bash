# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/faderport.bash
# @brief PreSonus FaderPort Classic V1 hardware control, LEDs, motor fader, and PipeWire USB-MIDI keepalive.
# @description
# Provides note/control lookup tables (`ctrl_notes`, `ctrl_note_toggles`), 10-bit
# motor fader byte conversion (`_ctrl_vol_to_hex`), cached LED updates (`set_led`),
# Native Mode initialization (`ctrl_init`), full 5-parameter state synchronization
# (`ctrl_init_states`), and PipeWire USB-MIDI OUT keepalive (`_ctrl_keepalive_usb_out`).

libsh guard && return 0

libsh source core/msg audio/audio

: "${CTRL_PORT:=FaderPort}"

declare -ga _LED_STATE=()

# PreSonus FaderPort note/control names
# shellcheck disable=SC2034
declare -gA ctrl_notes=(
	[0]="Transport User (Next)"
	[1]="Transport Punch (Prev)"
	[2]="Transport Shift"
	[3]="RTZ Start Rewind (<<)"
	[4]="RTZ End Fast Fwd (>>)"
	[5]="RTZ Stop ([])"
	[6]="Play (>)"
	[7]="Record (O)"
	[8]="Fader Mode Touch"
	[9]="Fader Mode Write"
	[10]="Fader Mode Read"
	[11]="Window View Mix"
	[12]="Window View Proj"
	[13]="Window View Trns"
	[14]="Window View Undo(Redo)"
	[15]="Transport Loop (Mark)"
	[16]="Rec"
	[17]="Solo"
	[18]="Mute"
	[19]="Channel Select <"
	[20]="Channel Select Bank"
	[21]="Channel Select >"
	[22]="Channel Select Output"
	[23]="Fader Mode Off"
	[127]="Fader tap"
	[150]="Rotary right"
	[151]="Rotary left"
	[200]="Volume"
)

# FaderPort button behavior: 0 = toggle, 1 = momentary
# shellcheck disable=SC2034
declare -gA ctrl_note_toggles=(
	[0]="1"  [1]="0"  [2]="1"  [3]="1"  [4]="1"  [5]="1"  [6]="1"  [7]="1"  [8]="1"  [9]="1"
	[10]="1" [11]="1" [12]="1" [13]="1" [14]="1" [15]="1" [16]="1" [17]="0" [18]="0" [19]="1"
	[20]="1" [21]="1" [22]="0" [23]="1"
)

# Set FaderPort LED state (0..23), skipping redundant MIDI writes via cache
# Note: When Carla is closed, PipeWire closes Midi-Bridge's connection to FaderPort,
# causing Linux snd-usb-audio to idle outgoing USB OUT URBs unless kept awake by
# _ctrl_keepalive_usb_out().
set_led() {
	local note="${1:-}"
	local on="${2:-0}"
	[[ -z "$CTRL_PORT" || -z "$note" || "$note" == *[!0-9]* ]] && return 0
	(( note > 23 )) && return 0

	(( on = on ? 1 : 0 ))
	[[ "${_LED_STATE[note]:-}" == "$on" ]] && return 0

	local led_note=$(( (note & ~7) + (7 - (note & 7)) ))
	local note_hex="" state_hex=""
	printf -v note_hex "%02X" "$led_note"
	printf -v state_hex "%02X" "$on"

	if _audio_midi_send "$CTRL_PORT" "A0 $note_hex $state_hex"; then
		_LED_STATE[note]=$on
	else
		msg_warn "set_led failed for note $note on" "'$CTRL_PORT'"
	fi
}

# Convert volume CC (0..MAX_CC) to FaderPort right-justified 10-bit motor fader bytes
_ctrl_vol_to_hex() {
	local -n _ctrl_vol_to_hex_out="$1"
	local vol="$2" val10=0
	if (( vol <= 64 )); then
		val10=$(( (vol * 784 + 32) / 64 ))
	else
		val10=$(( 784 + ((vol - 64) * 216 + ((MAX_CC - 64) / 2)) / (MAX_CC - 64) ))
	fi
	(( val10 > 1000 )) && val10=1000
	(( val10 < 0 )) && val10=0

	msb=$(( (val10 >> 7) & 0x07 ))
	lsb=$(( val10 & 0x7F ))
	printf -v _ctrl_vol_to_hex_out "B0 00 %02X B0 20 %02X" "$msb" "$lsb"
}

# Wake up FaderPort Classic Native Mode ADC and turn off all 24 LEDs
ctrl_init() {
	if ! _audio_midi_send "$CTRL_PORT" "91 00 64 F0 00 01 06 02 01 01 F7 \
		A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 \
		A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 \
		A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00" 2>/dev/null; then
		msg_error "PreSonus FaderPort not found on" "'$CTRL_PORT'"
		return 1
	fi

	local n=0
	for n in {0..23}; do
		_LED_STATE[n]=0
	done
}

# Flush stale ALSA sequencer subscriptions in fob-out.py after USB disconnect
ctrl_reset_midi_out() {
	if [[ -n "${out_wfd:-}" ]]; then
		{ printf 'RESET\n' >&"$out_wfd"; } 2>/dev/null || true
	fi
}

# Read/initialize all 5 audio states and sync Carla, PipeWire, motor fader, and LEDs
ctrl_init_states() {
	local muted=0 vol=0 pan=0 comp1=0 channel=0
	local vol_hex="" pan_hex="" comp_hex="" abx_hex="" carla_midi="" ctrl_hex=""

	get_mute muted
	get_volume vol
	get_stereo_pan pan
	get_compressor1 comp1
	get_abx_channel channel

	_CACHED_VOL="$vol"

	printf -v vol_hex "%02X" "$vol"
	printf -v pan_hex "%02X" "$pan"
	(( comp1 )) && comp_hex="7F" || comp_hex="00"
	printf -v abx_hex "%02X" "$(( channel * 26 ))"

	carla_midi="$CARLA_MCHAN_MASTER_VOL $CARLA_CC_MASTER_VOL $vol_hex"
	carla_midi+=" $CARLA_MCHAN_MASTER_VOL 0A $pan_hex"
	carla_midi+=" $CARLA_MCHAN_COMP1 11 $comp_hex"
	carla_midi+=" $CARLA_MCHAN_ABX 10 $abx_hex"

	_audio_midi_send "$HOST_PORT" "$carla_midi" || true

	if [[ -z "$_CARLA_SINK_ID" ]]; then
		get_carla_sink_id _CARLA_SINK_ID || true
	fi
	wpctl set-mute "${_CARLA_SINK_ID:-@DEFAULT_AUDIO_SINK@}" "$muted" &

	if [[ -n "$CTRL_PORT" ]]; then
		_ctrl_vol_to_hex ctrl_hex "$vol"
		_audio_midi_send "$CTRL_PORT" "$ctrl_hex" || true
	fi

	set_led 18 "$muted"
	set_led 17 $(( pan == PAN_VAL_CENTER ))
	set_led 1 "$comp1"
	set_led 22 $(( channel == DEFAULT_CHANNEL1 ))

	_ctrl_keepalive_usb_out || true
	return 0
}

# Keep PipeWire's USB-MIDI OUT stream awake so FaderPort LEDs, motor fader, and
# Native Mode SysEx initialization work reliably whether Carla is open or closed.
#
# Why this is required (PipeWire Midi-Bridge + FaderPort Classic V1 behavior):
#   1. On cold USB power-up, the PreSonus FaderPort Classic V1 always boots into
#      HUI mode (`Write` LED lit) and ignores button/fader/pan events (emitting
#      only CC 15 / CC 47 capacitive touch) until it receives the Native Mode
#      wake-up sequence (`91 00 64` + SysEx `F0 00 01 06 02 01 01 F7`).
#   2. Under PipeWire, `Midi-Bridge:FaderPort MIDI 1 (playback)` leaves the
#      underlying `snd-usb-audio` USB-MIDI OUT URB stream closed (silently
#      dropping all outbound ALSA sequencer traffic to `24:0`) until at least
#      one PipeWire MIDI capture port is linked to it.
#   3. PipeWire's `Midi-Bridge` ignores ALSA ports tagged `PORT_TYPE_APPLICATION`,
#      so `fob-out.py` exposes a silent `PORT_TYPE_MIDI_GENERIC` port named
#      `fob-keepalive` (`Midi-Bridge:fob-keepalive (capture)`). Linking it to
#      `Midi-Bridge:FaderPort MIDI 1 (playback)` keeps the USB-MIDI OUT endpoint
#      open continuously with zero leaked Carla CCs and zero kernel modprobe
#      tweaks. (Note: holding `Stop` ~2s -> `Output` enters Ableton LIVE/MCU
#      mode, which uses different note numbers; `Stop` ~2s -> `Undo` exits it.)
_ctrl_keepalive_usb_out() {
	local line="" ctrl_in=""
	while IFS= read -r line; do
		if [[ "$line" == *"$CTRL_PORT"* && "$line" == *"(playback)"* ]]; then
			ctrl_in="$line"
			break
		fi
	done < <(pw-link -i 2>/dev/null)

	if [[ -n "$ctrl_in" ]]; then
		pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "$ctrl_in" 2>/dev/null || true
	fi
	return 0
}

