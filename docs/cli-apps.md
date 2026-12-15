<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# bin/fob

Unified PreSonus FaderPort Classic V1 to Carla (OSC) bidirectional bridge daemon.

## Overview

Connects a PreSonus FaderPort Classic V1 MIDI control surface to a Linux Carla
audio plugin rack, bridging hardware fader, rotary pan, and transport/utility
buttons with Carla OSC callbacks and plugin parameters.

Depends on **LibSH** along with external CLI utilities: `aseqdump`, `oscdump`,
`pw-link`, `python3` (`libasound.so.2`), and `stdbuf`.

### Usage

```text
fob [ help | version ]
```

`fob` takes no runtime options other than `help` or `version`.

> **Hardware Note (FaderPort Classic V1):** On cold USB power-up, the unit boots in HUI mode (`Write` LED lit). `fob` automatically links PipeWire's `Midi-Bridge` keepalive port and sends the Native Mode SysEx handshake (`91 00 64` + `F0 00 01 06 02 01 01 F7`) on connect—no manual button presses are needed. *(If the unit was manually switched into Ableton LIVE/MCU mode via `Stop` + `Output`, hold **Stop (`[]`)** for ~2 seconds and press **Undo** to return to default mode so `fob` can re-initialize Native Mode.)*

### Audio Event Handling Matrix

| Link | Direction | Transport | Health / Reconnect Rule |
| :--- | :--- | :--- | :--- |
| `fob > rack` | Outbound | Persistent ALSA seq (`libasound`) + `pw-link` | Checked on `TICK`; re-syncs all 5 states when Carla starts. |
| `fob < rack` | Inbound | `oscdump` TCP listener -> OSC stream | Stays open permanently; re-sends `/register` on Carla `0->1`. |
| `fob > fp` | Outbound | Persistent ALSA seq (`libasound`) | Kept alive by `_fp_keepalive_usb_out`; inits on FP connect. |
| `fob < fp` | Inbound | `aseqdump -p "$FP_PORT"` -> FP stream | Self-healing subshell emits `FP CONNECTED` / `DISCONNECTED`. |
| `zudio > fob` | Inbound | Named FIFO (`$FOB_CMD_FIFO`) -> `CMD` stream | Non-blocking command queue for zero-latency CLI control. |

### Event Producers & Outbound Worker (Zero-Polling Multiplexed Stream)

Instead of polling file descriptors with `read -t`, four blocking kernel-scheduled
background producers write tagged lines (`FP ...`, `OSC ...`, `CMD ...`, `TICK ...`)
into a single anonymous FIFO pipe (`$mux_fd`), while a persistent `python3`
outbound worker handles all ALSA MIDI and OSC socket writes with zero `fork()` overhead:

* **Producer 1 (`_start_osc_feeder`):** Event-driven Carla OSC stream (`stdbuf -o0 oscdump`). Blocks in the kernel until an OSC packet arrives on `LISTENER_PORT` and emits `OSC <line>`.
* **Producer 2 (`_start_fp_feeder`):** Event-driven FaderPort MIDI stream (`stdbuf -oL aseqdump`) with automatic USB hotplug recovery. Blocks in the kernel until a MIDI event arrives or the USB device disconnects, emitting `FP CONNECTED`, `FP <event>`, or `FP DISCONNECTED`.
* **Producer 3 (`_start_tick_feeder`):** Low-frequency health timer (`sleep "$CARLA_HEALTH_INTERVAL"`) that emits `TICK check` to trigger Carla port/link health verification.
* **Producer 4 (`_start_cmd_feeder`):** Event-driven local command listener on `$FOB_CMD_FIFO` (`zudio` -> `fob`), blocking in the kernel until a CLI command arrives.
* **Outbound Worker (`_start_out_worker`):** Persistent `python3` process using `ctypes` (`libasound.so.2`) for ALSA sequencer MIDI output and native sockets for Carla OSC `/register` & `/unregister`, eliminating per-event process-spawn jitter (~2–15 ms -> ~0.15 ms).

### Architecture & Power Efficiency Notes

* **Zero Polling & Ultra-Low CPU Usage:** The main loop executes `read -r tag payload <&"$mux_fd"`, sleeping inside the Linux kernel until a producer flushes a line. Because there is no busy-wait or `read -t` polling loop, `fob` consumes near-zero idle CPU and allows the CPU to enter deep power-saving C-states while delivering instant fader response.
* **Single-Process State Consistency:** All state variables (`fader_touched`, `_CACHED_VOL`, `fp_connected`, `carla_connected`, `_LED_STATE`) live inside the main shell process, eliminating cross-process race conditions while syncing atomic tmpfs state files via LibSH.
* **PipeWire USB-MIDI Keepalive:** `_fp_keepalive_usb_out` links `Midi-Bridge:Midi Through Port-1 (capture)` to the FaderPort playback port via `pw-link`, keeping PipeWire's USB-MIDI OUT stream awake so FaderPort LEDs and the motorized fader continue working even when Carla is closed.

---

# bin/gen-docs

Generates SPDX-licensed Markdown API and CLI reference docs using `shdoc`.

## Overview

Scans `libsh.bash`, all `.bash`/`.sh` modules under `lib/`, and executable scripts
in `bin/` to build `docs/reference.md` and `docs/cli-apps.md`.

---

# bin/shellcheck

LibSH-aware ShellCheck wrapper with zero-boilerplate transitive import resolution.

## Overview

Wraps the system `shellcheck` binary so developers, editors (VS Code, Neovim,
Emacs, JetBrains), and CI runners can lint LibSH scripts without sprinkling
`# shellcheck source=...` comments across source files.

On each run, builds a single unified shadow directory mirroring `LIBSH_PATH`
(preserving colon-separated search precedence and `.bash` -> `.sh` fallback
semantics) alongside target files, rewriting `libsh|, source|.` lines into
native `. "..."` statements on the exact same line number.

---

# bin/zudio

Simple command-line audio switcher (mute, channel, device, pan, compressor).

## Overview

A lightweight CLI audio switcher designed for quick terminal control or custom
GNOME menu shortcuts. Depends on **LibSH**.

When the `fob` bridge daemon is running, `zudio` dispatches commands directly
to `fob`'s event FIFO (`$FOB_CMD_FIFO`) in under 0.1 ms with zero subprocess
forks. If `fob` is not running, `zudio` falls back to executing the `audio/audio`
and `audio/faderport` library calls directly.

See `_zudio_usage()` in `bin/zudio` (or run `zudio --help`) for full usage details.

### Usage

```text
zudio {target} {command}
```

### Targets & Commands

* `sink { USB_DAC | DELL_Speakerphone | Built-in_audio | NuraPhones }` — Switch active hardware audio sink.
* `pan { 0..127 | hard-right | hard-left | center | right | left }` — Set stereo pan position.
* `mute { on | off | toggle }` — Control audio mute state.
* `channel { 0..4 | toggle }` — Select A/B Tester channel (`0` mutes A/B Tester; `toggle` switches between `DEFAULT_CHANNEL1` and `DEFAULT_CHANNEL2`).
* `compressor1 { on | off | toggle }` — Toggle `compressor1` state.
