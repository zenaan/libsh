# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file audio/host/.module.bash
# @version 0.1.0
# @brief Audio plugin host and system mixer adapter contract.
# @description
#   A host adapter bridges canonical normalized micro-unit parameters (`0..1000000`)
#   with an audio plugin host or mixer backend (e.g., `carla_osc`, `pipewire_cli`).
#
#   ### Architectural Rules
#   - **Multi-Instance Safe (`$host_id`):** Every entry point accepts the configured
#     host alias (`$host_id`, e.g., `carla`) as `$1` and keys internal state maps
#     by `$host_id` (`_carla_plugin_ids["${host_id}:${plugin_name}"]`).
#   - **Zero Controller Coupling:** Host adapters never reference FaderPort notes,
#     LEDs, or surface IDs; they emit normalized events via `fob_on_host_event`.
#   - **Naming Rule:** All `local -n` nameref variables follow `_audio_host_<lib>_<func>_<var>`.
#
#   ### Standard Host Adapter Entry Points (`host_<driver>_*`)
#   1. `host_<driver>_init <host_id> <osc_url> <listener_url> [carxp_path]`
#      Registers with the host and pre-populates plugin slot IDs from `.carxp` if available.
#   2. `host_<driver>_reset <host_id>`
#      Clears cached plugin slot IDs on host disconnect.
#   3. `host_<driver>_parse <host_id> <raw_line>`
#      Parses one inbound OSC callback line, updates plugin slot maps on `op=1`/`op=20`,
#      and invokes `fob_on_host_event "<host_id>" "<plugin_name>" "<target>" "<raw_float>"`.
#   4. `host_<driver>_send_param <host_id> <midi_port> <midi_ch_hex> <midi_cc_hex> <norm_val>`
#      Scales `norm_val` (`0..1000000`) to `0..127` and dispatches MIDI CC to the host.

[[ -v AUDIO_HOST_VERSION ]] || readonly AUDIO_HOST_VERSION="0.1.0"
