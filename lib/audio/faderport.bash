# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/faderport.bash
# @version 0.1.0
# @brief PreSonus FaderPort Classic V1 hardware control, LEDs, motor fader, and PipeWire USB-MIDI keepalive.
# @description
# Provides note/control lookup tables (`ctrl_notes`, `ctrl_note_toggles`), 10-bit
# motor fader byte conversion (`_ctrl_vol_to_hex`), cached LED updates (`set_led`),
# Native Mode initialization (`ctrl_init`), full 5-parameter state synchronization
# (`ctrl_init_states`), and PipeWire USB-MIDI OUT keepalive (`_ctrl_keepalive_usb_out`).

libsh guard && return 0
[[ -v AUDIO_FADERPORT_VERSION ]] || readonly AUDIO_FADERPORT_VERSION="0.1.0"

libsh source core/msg audio/audio audio/ctrl/faderport_v1

: "${CTRL_PORT:=FaderPort}"

ctrl_fp_bind_port "fp1" "$CTRL_PORT"

declare -ga _LED_STATE=()

# Legacy note/control lookup tables kept until bin/fob migrates to compiled YAML config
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

# shellcheck disable=SC2034
declare -gA ctrl_note_toggles=(
	[0]="1"  [1]="0"  [2]="1"  [3]="1"  [4]="1"  [5]="1"  [6]="1"  [7]="1"  [8]="1"  [9]="1"
	[10]="1" [11]="1" [12]="1" [13]="1" [14]="1" [15]="1" [16]="1" [17]="0" [18]="0" [19]="1"
	[20]="1" [21]="1" [22]="0" [23]="1"
)

set_led() {
	ctrl_fp_set_led_note "fp1" "${1:-}" "${2:-0}"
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
	ctrl_fp_norm_to_fader_hex _ctrl_vol_to_hex_out "$(( val10 * 1000 ))"
}

# Wake up FaderPort Classic Native Mode ADC and turn off all 24 LEDs
ctrl_init() {
	ctrl_fp_bind_port "fp1" "$CTRL_PORT"
	ctrl_fp_init "fp1"
}

# Flush stale ALSA sequencer subscriptions in fob-out.py after USB disconnect
ctrl_reset_midi_out() {
	ctrl_fp_reset "fp1"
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

_ctrl_keepalive_usb_out() {
	ctrl_fp_bind_port "fp1" "$CTRL_PORT"
	ctrl_fp_keepalive_usb_out "fp1"
}
