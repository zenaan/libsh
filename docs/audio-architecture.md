<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH Audio Architecture & Applications Overview

This document is the single source of truth for LibSH's audio subsystem architecture, runtime event model, declarative surface-driver design, and user-facing audio applications.

> **Related Docs:** For generated API signatures see [`docs/reference.md`](reference.md). For CLI usage see [`docs/cli-apps.md`](cli-apps.md). For non-negotiable Bash invariants (nameref prefixes, zero-fork hot paths, `set -euo pipefail` safety) see [`docs/vital-coding-rules.md`](vital-coding-rules.md).

---

## 1. Audio Applications Overview

LibSH ships a layered Linux audio control stack built around a central zero-polling event multiplexer (`fob`) and modular command/UI frontends (`zudio`):

| Component | Role | Status & Roadmap |
| :--- | :--- | :--- |
| **`bin/fob`** | **Core Event Multiplexer & Bridge Daemon:** Routes normalized events between physical MIDI control surfaces, audio plugin hosts (Carla), PipeWire/WirePlumber, system power (`PrepareForSleep`), and CLI/UI clients. | Active (`v0.4.0`) |
| **`bin/zudio`** | **CLI Commander & Inspector:** Dispatches parameter changes over `$FOB_CMD_FIFO`, inspects live tmpfs state and compiled YAML schemas (`status`, `list`, `tree`, `dump`, `lint`), converts multi-unit values (`cc`, `pct`, `db`, `bipolar`, `norm`), and probes live Carla OSC targets. | Active (`v0.4.0`); planned interactive setup **wizard** and optional **GUI wrapper** |
| **`lib/audio/fob-bridge.py`** | **Persistent Bidirectional I/O Worker:** Single persistent `python3` process (`ctypes` `libasound.so.2` + `select.select()`) handling outbound ALSA sequencer MIDI + Carla OSC sends and inbound OSC TCP/UDP packets without `fork()` overhead. | Active |
| **`lib/audio/surface.bash`** | **Surface State Machine:** Tracks active layers (`_surf_layer`), momentary vs. toggle shift holds, double-click/chord detection, and timer callbacks (`TIMER`). | Active |
| **`lib/audio/ctrl/midi_surface.bash`** | **Declarative MIDI Surface Driver Engine:** Hardware-agnostic GNU Bash driver executing declarative YAML surface definitions and localized string catalogs (`labels.<lang>.yml`). | Refactoring `faderport_v1` from imperative Bash to declarative YAML |
| **`lib/audio/host/*`** | **Audio Host Adapters:** Translates canonical micro-units (`0..1000000`) to/from host-specific protocols and curves (e.g., `carla_osc.bash`, PipeWire sink/mute controls). | Active |

---

## 2. Core Architectural Principles

1. **Canonical Micro-Unit Parameter Space (`0..1000000`):**
   Every logical parameter (`master.vol`, `master.pan`, `master.mute`, `routing.abx`, `fx.comp1`, etc.) is stored and routed internally as an integer in `[0..1000000]`.
   * **Surface Drivers** convert hardware resolutions (10-bit fader, relative rotary encoder, button gates) into `0..1000000` on input and back to LED/motor commands on feedback.
   * **Host Adapters** map `0..1000000` onto target curves (`linear`, `db`, `bipolar`, `bool`, `enum_range`, `enum_set`, `midi_7bit`).
   * **Frontends (`zudio`)** translate human units (`%`, `dB`, `cc`, `bipolar`, `idx`, `on`/`off`) at the CLI boundary via `lib/audio/scale.bash`.

2. **Declarative Snap-To Detents & Anti-Jitter Hysteresis (`lib/audio/types.yml` & `defaults.yml`):**
   Physical faders and rotary encoders suffer from quantization gaps (7-bit MIDI `0..127` or 10-bit fader steps) that can prevent hitting exact unity gain (`0 dB` / `100%`) or stereo center (`0.0`), and analog/ADC noise near a snap boundary can cause LED or parameter chatter.
   * **Snap Mode Types (`lib/audio/types.yml`):** Declares supported snap evaluators (`none`, `micro_abs`, `pct`).
   * **Schmitt-Trigger Hysteresis (`enter_radius` & `exit_radius`):** Defined per snap point in `lib/audio/defaults.yml` (e.g., `master.vol` unity gain at `784000`, `master.pan` center at `500000`).
     * **Relative controls (encoders):** Snap commits the exact target value into `STATE` upon entering `enter_radius`; breaking out of the well naturally requires accumulated relative steps exceeding the radius.
     * **Absolute controls (faders):** Latch onto the snapped target when `abs(raw - target) <= enter_radius` and remain latched until `abs(raw - target) > exit_radius` (`exit_radius > enter_radius`), preventing boundary flicker.

3. **Zero-Polling Kernel-Scheduled Event Multiplexing (`core/event`):**
   `bin/fob` never runs `read -t` busy-wait loops. Blocking background feeders write tagged lines (`CTRL`, `HOST`, `CMD`, `TICK`, `TIMER`, `CFG`, `POWER`) into a single anonymous FIFO (`$EVENT_MUX_WFD`), allowing the main process to sleep in the kernel with near-zero idle CPU until an event arrives.

4. **Single-Process State Ownership & Three-Bucket Storage:**
   All authoritative runtime state (`STATE`, `ACTIVE_SHADOW`, `_param_holds`) lives in the main `fob` process and persists across three isolated buckets under `STATE_DIR="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-fob"`:
   * **Compiled Config (`$STATE_DIR/config.compiled.bash`):** Three-tier YAML (`lib/audio/types.yml` -> `lib/audio/defaults.yml` -> `~/.config/fob/config.yml`, with `etc/fob-example-config.yml` as user template) compiled via `lib/core/yaml.bash` (`yaml_compile` / `lib/core/yaml-compile.py`) and hot-reloaded automatically via `inotifywait` (`CFG` stream). Manual inspection or compilation can also be invoked via `zudio dump`, `zudio lint`, or `yaml_compile`.
   * **Logical Parameter State (`$STATE_DIR/state.env`):** Canonical `STATE` and `ACTIVE_SHADOW` arrays flushed according to `state_flush` policy (`discrete`, `always`, `exit`), with optional reboot persistence in `~/.local/state/fob/state.env`.
   * **Ephemeral Hardware Latches (RAM):** Per-instance driver state (`_ctrl_touched`, `_ctrl_msb`, `_ctrl_led_cache`, `_ctrl_last_norm`, `_ctrl_snap_latched`) keyed by `dev_id` (`fp1`, `fp2`, ...) and reset cleanly on USB disconnect or system suspend.

5. **Strict Layer Isolation:**
   * **Surface Drivers (`lib/audio/ctrl/*`)** have **zero** knowledge of Carla, PipeWire, `state.env`, or user bindings.
   * **Host Adapters (`lib/audio/host/*`)** have **zero** knowledge of physical control surfaces.
   * **`bin/fob`** is the sole routing coordinator linking semantic control events (`fob_on_ctrl_event`), surface gestures (`surface_on_event`), parameter state (`_fob_apply_param`), and host callbacks (`fob_on_host_event`).

---

## 3. Event Flow & Producer Topology

| Stream Tag | Producer | Transport | Responsibility |
| :--- | :--- | :--- | :--- |
| **`CTRL`** | `_fob_feeder_ctrl` | `stdbuf -o0 aseqdump -p "$port_addr"` | Emits `CTRL CONNECTED`, `CTRL DISCONNECTED`, and raw MIDI lines with automatic USB hotplug recovery. |
| **`HOST`** | `fob-bridge.py` | Persistent `select()` TCP/UDP OSC socket | Emits inbound Carla parameter/plugin notifications (`HOST ...`) and handles outbound ALSA MIDI + OSC writes. |
| **`CMD`** | `_fob_feeder_cmd` | Named FIFO (`$FOB_CMD_FIFO`) | Receives non-blocking CLI/UI commands (`volume`, `pan`, `mute`, `set`, `shadow_cycle`, `quit`) from `zudio`. |
| **`TICK`** | `event_spawn_tick` | Kernel timer (`CARLA_HEALTH_INTERVAL`) | Checks `Carla:events-in` port availability and runs `_fob_run_sync_policy` on connect. |
| **`TIMER`** | `event_timer` | Scheduled one-shot/periodic timers | Drives hold thresholds and multi-tap timing inside `lib/audio/surface.bash`. |
| **`CFG`** | `_fob_feeder_cfg` | `inotifywait -m` | Recompiles and hot-reloads YAML config changes on save after schema validation. |
| **`POWER`** | `power_watch_start` | `org.freedesktop.login1` (`systemd-inhibit`) | Blanks surface LEDs on `SUSPEND` (`power_suspend_ack`) and re-initializes Native Mode + state sync on `RESUME`. |

---

## 4. Declarative YAML Surface Driver Architecture

To support new MIDI control surfaces without writing imperative per-device parsing code, surface drivers are split into three cleanly separated layers resolved via `libsh locate` across `LIBSH_PATH`:

1. **Surface Hardware Definition (`lib/audio/ctrl/<model>/driver.yml`):**
   Declares all device-specific protocol rules in pure YAML (validated against `lib/audio/types.yml` and `lib/audio/defaults.yml`):
   * **Identification & Transport:** ALSA port matching pattern, PipeWire USB-MIDI OUT keepalive requirement, and boot-mode detection rules (e.g., HUI CC 15 / CC 47 warning).
   * **Handshake & Lifecycle Sequences:** Cold-boot Native Mode wake-up hex (`91 00 64` + SysEx), suspend dark-state sequence, and resume re-init rules.
   * **Input Decoders:** Declarative mappings from raw `aseqdump` message patterns (Note, Polyphonic Aftertouch, Control Change MSB/LSB 10-bit/14-bit pairs, Pitch Bend) to semantic control IDs (`fader`, `fader_touch`, `pan_encoder`, `btn_*`), event modes (`abs`, `rel`, `gate`, `btn`), and value normalizers.
   * **Feedback Encoders:** Declarative rules for LED addressing (including hardware quirks such as per-bank 8-bit reversal) and motorized fader feedback (including two-pulse drive thresholds for large jumps).

2. **Localized Surface Labels (`lib/audio/ctrl/<model>/labels.<lang>.yml`):**
   Uses **BCP 47 / ISO 639-1** language tags (`en`, `de`, `fr`, etc., resolved from `$LC_MESSAGES`/`$LANG` or user config via `libsh locate` with fallback to `labels.en.yml`). Translators edit only localized label strings without touching MIDI/SysEx definitions. Each device **must** include `labels.en.yml`.

3. **Generic GNU Bash Surface Driver Engine (`lib/audio/ctrl/midi_surface.bash`):**
   * Loads compiled surface definitions (`dev_id` -> `model`) and exposes a uniform multi-instance driver contract (`ctrl_surface_bind`, `ctrl_surface_init`, `ctrl_surface_parse`, `ctrl_surface_feedback`, `ctrl_surface_suspend`, `ctrl_surface_resume`, `ctrl_surface_reset`).
   * Enforces zero-fork execution on hot paths (`ctrl_surface_parse` and `ctrl_surface_feedback`) using pre-compiled Bash associative arrays generated by `yaml-compile.py`.
   * Legacy single-device shim `lib/audio/faderport.bash` will be removed once `faderport_v1` is fully migrated and verified against the driver contract test suite.
