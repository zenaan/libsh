# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH audio/faderport - PreSonus FaderPort Classic v1 hardware control, LEDs & motor fader
#
# Functions:
#  - fp_init          Wake up FaderPort Native Mode and clear all 24 LEDs
#  - fp_init_states   Sync saved audio states to Carla, PipeWire, motor fader, and LEDs
#  - set_led <note_0_23> <0|1>

libsh guard && return 0

libsh source core/msg audio/audio

: "${FP_PORT:=FaderPort}"

declare -ga _LED_STATE=()

# PreSonus FaderPort note/control names
# shellcheck disable=SC2034
declare -gA fp_notes=(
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
declare -gA fp_note_toggles=(
	[0]="1"  [1]="0"  [2]="1"  [3]="1"  [4]="1"  [5]="1"  [6]="1"  [7]="1"  [8]="1"  [9]="1"
	[10]="1" [11]="1" [12]="1" [13]="1" [14]="1" [15]="1" [16]="1" [17]="0" [18]="0" [19]="1"
	[20]="1" [21]="1" [22]="0" [23]="1"
)

# Set FaderPort LED state (0..23), skipping redundant MIDI writes via cache
# Bug: when carla is not running, aseqsend -p FaderPort "A0 15 01" (both 00 and 01) returns exit code 0 (so set_led never prints "set_led failed"), yet the hardware LED does nothing once Carla is closed
# Why: When Carla is running, PipeWire's JACK/ALSA MIDI bridge (Midi-Bridge) holds an active isochronous USB-MIDI polling stream open to the FaderPort's USB endpoint (snd-usb-audio). On the PreSonus FaderPort Classic V1 (an older USB 1.1 full-speed MIDI class device), the Linux snd-usb-audio driver suspends/idles outgoing USB OUT URBs unless an active ALSA MIDI client keeps the USB stream awake—which Carla's MIDI bridge was doing!
# When Carla quits, PipeWire closes Midi-Bridge's connection to the FaderPort, and incoming MIDI (button presses/fader slides) still arrives on the USB IN endpoint while outgoing aseqsend commands sit or drop on the idle USB OUT endpoint.
# (Bonus insight: if you ever want outgoing LEDs/fader motor to work without Carla running, keeping a dummy ALSA sequencer port or aconnect / pw-link active on Midi-Bridge:FaderPort keeps the USB OUT endpoint awake!)
set_led() {
	local note="${1:-}"
	local on="${2:-0}"
	[[ -z "$FP_PORT" || -z "$note" || "$note" == *[!0-9]* ]] && return 0
	(( note > 23 )) && return 0

	(( on = on ? 1 : 0 ))
	[[ "${_LED_STATE[note]:-}" == "$on" ]] && return 0

	local led_note=$(( (note & ~7) + (7 - (note & 7)) ))
	local note_hex="" state_hex=""
	printf -v note_hex "%02X" "$led_note"
	printf -v state_hex "%02X" "$on"
	#echo "______ aseqsend -p \"$FP_PORT\" \"A0 $note_hex $state_hex\""
	if aseqsend -p "$FP_PORT" "A0 $note_hex $state_hex" ; then # 2>/dev/null; then
		_LED_STATE[note]=$on
	else
		msg_warn "set_led failed for note $note on" "'$FP_PORT'"
	fi
}

# Convert volume CC (0..MAX_CC) to FaderPort right-justified 10-bit motor fader bytes
_fp_vol_to_hex() {
	local -n _out_hex="$1"
	local vol="$2" val10=0 msb=0 lsb=0

	if (( vol <= 64 )); then
		val10=$(( (vol * 784 + 32) / 64 ))
	else
		val10=$(( 784 + ((vol - 64) * 216 + ((MAX_CC - 64) / 2)) / (MAX_CC - 64) ))
	fi
	(( val10 > 1000 )) && val10=1000
	(( val10 < 0 )) && val10=0

	msb=$(( (val10 >> 7) & 0x07 ))
	lsb=$(( val10 & 0x7F ))
	printf -v _out_hex "B0 00 %02X B0 20 %02X" "$msb" "$lsb"
}

# Wake up FaderPort Classic Native Mode ADC and turn off all 24 LEDs
fp_init() {
	#if ! aseqsend -p "$FP_PORT" "91 00 64 F0 00 01 06 02 01 01 F7" 2>/dev/null; then
    #    msg_error "PreSonus FaderPort not found on" "'$FP_PORT'"
    #    return 1
    #fi
    #sleep 0.25
    #aseqsend -p "$FP_PORT" "A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 \
    #    A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 \
    #    A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00" 2>/dev/null || true

	#aseqsend -p "$FP_PORT" "91 00 64 F0 00 01 06 02 01 01 F7 A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00"

	if ! aseqsend -p "$FP_PORT" "91 00 64 F0 00 01 06 02 01 01 F7 \
		A0 00 00 A0 01 00 A0 02 00 A0 03 00 A0 04 00 A0 05 00 A0 06 00 A0 07 00 \
		A0 08 00 A0 09 00 A0 0A 00 A0 0B 00 A0 0C 00 A0 0D 00 A0 0E 00 A0 0F 00 \
		A0 10 00 A0 11 00 A0 12 00 A0 13 00 A0 14 00 A0 15 00 A0 16 00 A0 17 00" 2>/dev/null; then
		msg_error "PreSonus FaderPort not found on" "'$FP_PORT'"
		return 1
	fi

	local n=0
	for n in {0..23}; do
		_LED_STATE[n]=0
	done
}

# Read/initialize all 5 audio states and sync Carla, PipeWire, motor fader, and LEDs
fp_init_states() {
	local muted=0 vol=0 pan=0 comp1=0 channel=0
	local vol_hex="" pan_hex="" comp_hex="" abx_hex="" carla_midi="" fp_hex=""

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

	aseqsend -p "$CARLA_PORT" "$carla_midi" 2>/dev/null || true

	if [[ -z "$_CARLA_SINK_ID" ]]; then
		get_carla_sink_id _CARLA_SINK_ID || true
	fi
	wpctl set-mute "${_CARLA_SINK_ID:-@DEFAULT_AUDIO_SINK@}" "$muted" &

	if [[ -n "$FP_PORT" ]]; then
		_fp_vol_to_hex fp_hex "$vol"
		aseqsend -p "$FP_PORT" "$fp_hex" 2>/dev/null || true
	fi

	set_led 18 "$muted"
	set_led 17 $(( pan == PAN_VAL_CENTER ))
	set_led 1 "$comp1"
	set_led 22 $(( channel == DEFAULT_CHANNEL1 ))

	_fp_keepalive_usb_out || true
	return 0
}

_fp_keepalive_usb_out() {
	local fp_in=""
	# Find PipeWire's FaderPort playback (input) port name dynamically
	while IFS= read -r line; do
		if [[ "$line" == *"FaderPort"* && "$line" == *"(playback)"* ]]; then
			fp_in="$line"
			break
		fi
	done < <(pw-link -i 2>/dev/null)

	if [[ -n "$fp_in" ]]; then
		#pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "$fp_in" 2>/dev/null || true
		# Using Port-1 avoids forwarding Carla's Port-0 CC traffic to the FaderPort:
		pw-link "Midi-Bridge:Midi Through Port-1 (capture)" "$fp_in" 2>/dev/null || true
	fi
}

