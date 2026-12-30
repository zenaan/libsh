# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file audio/.module.bash
# @version 0.1.0
# @brief Unified Audio Control Bridge (`fob`, `zudio`) and PipeWire/Carla audio abstractions.
# @description
#   ### Core Architectural Decisions
#
#   1. **Canonical Normalized Micro-Units (`0..1000000`):**
#      - Every logical parameter inside `fob` is represented as a 64-bit integer
#        in `[0..1000000]` (`0.000000` to `1.000000` scaled by 10^6), giving
#        sub-0.001 dB precision across `-20 dB..+20 dB` sweeps and high-resolution
#        motorized faders using pure Bash integer arithmetic (`lib/audio/scale.bash`).
#      - **Controller Drivers (`lib/audio/ctrl/*`):** Convert hardware units
#        (10-bit fader `0..1000`, 7-bit encoder, 32-bit OSC floats) into `0..1000000`
#        on input and back to hardware units on feedback.
#      - **Host Adapters (`lib/audio/host/*`):** Map `0..1000000` to target curves
#        (`vol.linear_carla` `0.0..1.27`, `vol.db_trim` `-20.0..20.0`, `pan.bipolar`
#        `-1.0..1.0`, `bool`, `enum_range`).
#
#   2. **Three-Bucket State Separation (`$STATE_DIR`):**
#      - `STATE_DIR="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-fob"` (`0700` tmpfs).
#      - **Bucket A — Mapping Config (Persistent + Atomic Hot-Reload):**
#        Three-tier YAML (`etc/fob-types.yml` -> `etc/fob-defaults.yml` ->
#        `~/.config/fob/config.yml`) compiled via `python3 lib/core/yaml-compile.py`
#        into `$STATE_DIR/config.compiled.bash` (`CFG_FLAT`, `CFG_SETTINGS`, etc.).
#        Keys prefixed with `_` (e.g., `_description`) are introspection metadata
#        and skipped during schema iteration (`[[ "$k" == _* ]] && continue`).
#      - **Bucket B — Logical Parameter State (`$STATE_DIR/state.env`):**
#        Authoritative normalized values (`master.vol=784000`, `master.pan=500000`,
#        `master.mute=0`, `fx.comp1=1`) flushed according to `state_flush`
#        (`discrete` on touch-release/button-press, `always`, or `exit`), and
#        optionally saved to `~/.local/state/fob/state.env` on clean exit when
#        `persist_across_reboots: true`.
#      - **Bucket C — Controller Hardware State (`$STATE_DIR/ctrl.<dev_id>.env` / RAM):**
#        Ephemeral per-device hardware latches (`fader_touched`, `fader_msb`, LED
#        bitmasks, connection flags) keyed by user alias (`fp1`, `fp2`) and bound
#        to persistent udev/sysfs hardware IDs (`usb-PreSonus_FaderPort-00`).
#
#   3. **Async Producers -> Synchronous Core (`$mux_fd`):**
#      - Background kernel-blocking producers write tagged lines (`CTRL <dev> ...`,
#        `HOST <id> ...`, `CMD ...`, `TICK ...`, `CFG ...`, `TIMER ...`) to `$mux_fd`.
#      - `_start_cfg_feeder` runs `inotifywait` and compiles/validates YAML in the
#        background, atomically swapping `config.compiled.tmp` -> `config.compiled.bash`
#        and emitting `CFG RELOAD` (or `CFG ERROR <reason>` without dropping state).
#      - Outbound MIDI/OSC writes dispatch through persistent `lib/audio/fob-bridge.py`
#        (`AUDIO_MIDI_SEND_FN` / `AUDIO_OSC_SEND_FN`) with zero per-event forks.
#
#   4. **Desktop Portability & `fob` / `zudio` Lifecycle:**
#      - Decoupled from desktop-specific D-Bus APIs; relies strictly on PipeWire/
#        WirePlumber (`wpctl`, `pw-cli`, `pw-link`), XDG Base Directories, and
#        FreeDesktop `.desktop` autostart.
#      - `fob --replace` (and `CMD quit`) signals an existing daemon to exit cleanly
#        before acquiring `$FOB_LOCK_FILE` (`flock`), streamlining dev-tree testing
#        alongside `~/.local/bin/fob` installs (note: disable systemd/desktop
#        auto-restart or stop the service when testing `--replace`).
#      - `zudio` acts as a pure CLI emitter & introspection tool (`list`, `tree`,
#        `dump`, `lint`, `surface reset`, Carla OSC discovery/CC auto-assign) with
#        discoverable numbered startup prompts when `fob` is offline.
#
#   ### Verification & Linting Example
#   ```bash
#   python3 lib/core/yaml-compile.py --lint \
#     etc/fob-types.yml etc/fob-defaults.yml etc/fob-config-example.yml
#   ```

[[ -v AUDIO_VERSION ]] || readonly AUDIO_VERSION="0.1.0"
