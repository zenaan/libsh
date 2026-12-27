# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file audio/.module.sh
# @version 0.1.0
# @brief Audio control surface, MIDI, and DSP utilities.
# @description Libraries and worker assets for audio hardware integration, fader/controller mapping,
#   and audio host control.

[[ -v AUDIO_VERSION ]] || readonly AUDIO_VERSION="0.1.0"
