# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file audio/ctrl/.module.sh
# @version 0.1.0
# @brief MIDI Control surface hardware drivers.
# @description
#   A controller surface driver is a pure hardware abstraction layer for a (one
#   or more) particular audio control surface hardware device.
#   Each driver translates raw `aseqdump` MIDI streams into normalized semantic
#   control events (`fader`, `fader_touch`, `pan_encoder`, `btn_*`) and renders
#   LED / 10-bit motorized fader feedback.
#
#   A driver contains zero host (Carla/PipeWire) coupling and zero state
#   persistence policy.

[[ -v AUDIO_CTRL_VERSION ]] || readonly AUDIO_CTRL_VERSION="0.1.0"
