# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/faderport.bash
# @version 0.1.1
# @brief PreSonus FaderPort Classic V1 default-device (`fp1`) convenience facade.
# @description
# Provides thin single-surface (`fp1`) wrappers around `audio/ctrl/faderport_v1`
# for Native Mode initialization (`ctrl_init`), ALSA sequencer reset
# (`ctrl_reset_midi_out`), and PipeWire USB-MIDI OUT keepalive
# (`_ctrl_keepalive_usb_out`).

libsh guard && return 0
[[ -v AUDIO_FADERPORT_VERSION ]] || readonly AUDIO_FADERPORT_VERSION="0.1.0"

libsh source audio/ctrl/faderport_v1

: "${CTRL_PORT:=FaderPort}"

ctrl_fp_bind_port "fp1" "$CTRL_PORT"

# Wake up FaderPort Classic Native Mode ADC and turn off all 24 LEDs
ctrl_init() {
	ctrl_fp_bind_port "fp1" "$CTRL_PORT"
	ctrl_fp_init "fp1"
}

# Flush stale ALSA sequencer subscriptions in fob-bridge.py after USB disconnect
ctrl_reset_midi_out() {
	ctrl_fp_reset "fp1"
}

# Link PipeWire Midi Through capture port to FaderPort playback port to keep USB-MIDI awake
_ctrl_keepalive_usb_out() {
	ctrl_fp_bind_port "fp1" "$CTRL_PORT"
	ctrl_fp_keepalive_usb_out "fp1"
}
