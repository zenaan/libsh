# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file audio/ctrl/.module.bash
# @version 0.1.0
# @brief Hardware-agnostic MIDI/OSC control surface drivers/ driver contract.
# @description
#   A controller surface driver translates raw hardware streams (e.g., `aseqdump`
#   MIDI lines or OSC packets) into normalized semantic control events and renders
#   LED / motorized-fader feedback.
#
#   ### Architectural Rules
#   - **Multi-Instance Safe (`$dev_id`):** Every driver entry point accepts the
#     configured surface alias (`$dev_id`, e.g., `fp1`, `fp2`) as `$1` and keys
#     all internal associative state arrays by `$dev_id` (e.g.,
#     `_fp_fader_touched["$dev_id"]`, `_fp_fader_msb["$dev_id"]`) so multiple
#     identical controllers bound by USB hardware path/serial never collide.
#   - **Zero Persistence Policy & Zero Host Coupling:** Drivers never write to
#     `state.env` and never reference Carla or PipeWire. High-frequency stream
#     deferral (`fader_touch` hold tracking and dirty-flag flushing) is managed
#     strictly in the upper routing layer (`bin/fob`).
#   - **Canonical Units (`0..1000000`):** Continuous inputs (`abs`) are emitted in
#     `[0..1000000]` micro-units; feedback receives `[0..1000000]` micro-units.
#
#   ### Standard 5-Function Driver Contract (`ctrl_<driver>_*`)
#   1. `ctrl_<driver>_init <dev_id>`
#      Runs USB/PipeWire keepalive and sends hardware initialization SysEx.
#   2. `ctrl_<driver>_reset <dev_id>`
#      Clears ephemeral latches (MSB bytes, touch state, LED cache) on disconnect.
#   3. `ctrl_<driver>_parse <dev_id> <raw_line>`
#      Parses one raw hardware event and invokes:
#      `fob_on_ctrl_event "<dev_id>" "<control_id>" "<kind>" "<value>"`
#      - `abs`  : continuous absolute position (`0..1000000`, e.g., `fader`)
#      - `gate` : touch/sensor state (`1` or `0`, e.g., `fader_touch`)
#      - `rel`  : relative encoder delta (`+1` or `-1`, e.g., `pan_encoder`)
#      - `btn`  : discrete button press/release (`1` or `0`, e.g., `btn_mute`)
#   4. `ctrl_<driver>_feedback <dev_id> <control_id> <norm_val>`
#      Renders physical LED state or motorized fader position via `AUDIO_MIDI_SEND_FN`.
#   5. `ctrl_<driver>_sync_all <dev_id>`
#      Re-pushes all active parameter states to the surface on connect/reconnect.

[[ -v AUDIO_CTRL_VERSION ]] || readonly AUDIO_CTRL_VERSION="0.1.0"
