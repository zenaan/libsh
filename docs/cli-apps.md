<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# Bundled CLI Tools (`bin/`)

These standalone scripts use `libsh.bash` and provide utilities for audio routing, PreSonus FaderPort / Carla MIDI-OSC bridging, and media workflows.

---

## `faderport-carla-bridge` & `osc-faderport-carla-bridge`

A MIDI and OSC bridge pair connecting a **PreSonus FaderPort Classic (v1)** hardware controller to a Linux **Carla** audio effects rack.

* **Sources:** [`bin/faderport-carla-bridge`](../bin/faderport-carla-bridge), [`bin/osc-faderport-bridge`](../bin/osc-faderport-bridge)
* **Dependencies:** `libsh.bash`, Carla, ALSA MIDI / OSC utilities

### Usage
Each script currently accepts only help|version; run each directly as a bridge process:

```bash
faderport-carla-bridge [help|version]
osc-faderport-bridge [help|version]
```

---

## `zudio`

Controls audio output sinks, stereo panning, mute state, A/B channel routing, and compressor state.

* **Source:** [`bin/zudio`](../bin/zudio)
* **Dependencies:** `libsh.bash`

### Usage
```bash
zudio [help|version]
zudio {target} {command}
```

### Targets & Commands

| Target | Allowed Commands | Notes |
| :--- | :--- | :--- |
| `sink` | `USB_DAC` \| `DELL_Speakerphone` \| `Built-in_audio` \| `NuraPhones` | Switch active audio output sink. |
| `pan` | `0..127` \| `hard-right` \| `hard-left` \| `center` \| `right` \| `left` | Set stereo pan position. |
| `mute` | `on` \| `off` \| `toggle` | Control master mute state. |
| `channel` | `0..4` \| `toggle` | `0` mutes A/B Tester; `toggle` switches `DEFAULT_CHANNEL1/2`. |
| `compressor1` | `on` \| `off` \| `toggle` | Toggle or set compressor 1 state. |

### Examples
```bash
zudio sink USB_DAC
zudio pan center
zudio channel toggle
zudio compressor1 on
```

---

## `ytdlpz`

Wrapper around `yt-dlp` for audio/media downloads *(migration to `libsh.bash` in progress)*.

* **Source:** [`bin/ytdlpz`](../bin/ytdlpz)
* **Dependencies:** `yt-dlp`, `ffmpeg` *(and `libsh.bash` once migrated)*

### Usage
```bash
ytdlpz [OPTIONS] <URL>...
```

