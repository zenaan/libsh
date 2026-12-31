<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH API Reference

## Contents

* [libsh.bash](#libshbash) — Fast zero-fork GNU Bash 5.0+ library and module loader, tracker, and installer, and asset locator.
* **lib/**
  * **[lib/audio/](#libaudiomodulebash)** — Unified Audio Control Bridge (`fob`, `zudio`) and PipeWire/Carla audio abstractions.
    * [lib/audio/audio.bash](#libaudioaudiobash) — Carla MIDI control, PipeWire sink routing, and shared tmpfs audio state.
    * **[lib/audio/ctrl/](#libaudioctrlmodulebash)** — Hardware-agnostic MIDI/OSC control surface drivers/ driver contract.
      * [lib/audio/ctrl/faderport_v1.bash](#libaudioctrlfaderport-v1bash) — Multi-instance PreSonus FaderPort Classic V1 hardware driver.
    * [lib/audio/faderport.bash](#libaudiofaderportbash) — PreSonus FaderPort Classic V1 hardware control, LEDs, motor fader, and PipeWire USB-MIDI keepalive.
    * **[lib/audio/host/](#libaudiohostmodulebash)** — Audio plugin host and system mixer adapter contract.
      * [lib/audio/host/carla_osc.bash](#libaudiohostcarla-oscbash) — Multi-instance Carla OSC & MIDI-CC host adapter with generic .carxp slot resolution.
    * [lib/audio/pw.bash](#libaudiopwbash) — Zero-subshell PipeWire & WirePlumber node, port, and metadata helpers.
    * [lib/audio/scale.bash](#libaudioscalebash) — Zero-subshell fixed-point curve scaling between canonical micro-units (0..1000000) and host/controller domains.
    * [lib/audio/surface.bash](#libaudiosurfacebash) — Surface button interaction state machine, multi-button chords, and layer router.
  * **[lib/core/](#libcoremodulebash)** — Core runtime primitives for messaging, traps, locking, events, versioning, and configuration.
    * [lib/core/event.bash](#libcoreeventbash) — Zero-polling multiplexed event loop and background feeder manager.
    * [lib/core/lock.bash](#libcorelockbash) — Single-instance advisory file locking (`flock`) with optional `--replace` handoff.
    * [lib/core/msg.bash](#libcoremsgbash) — Stream-aware, theme-adaptive structured message output.
    * [lib/core/semver.bash](#libcoresemverbash) — Version comparison and validation helpers (`sort -V` / semver semantics).
    * [lib/core/trap.bash](#libcoretrapbash) — Composable LIFO EXIT cleanup stack with INT/TERM signal forwarding.
    * [lib/core/yaml.bash](#libcoreyamlbash) — Layered YAML-to-Bash compiler and mtime-cached config loader.
  * **[lib/fs/](#libfsmodulebash)** — Filesystem path canonicalization, inspection, and traversal utilities.
    * [lib/fs/path.bash](#libfspathbash) — Zero-subshell-on-fast-path canonical path resolution and filesystem path helpers.
  * **[lib/shm/](#libshmmodulebash)** — Shared-memory and low-latency state persistence helpers.
    * [lib/shm/state.bash](#libshmstatebash) — Atomic file-backed state persistence (designed for `/dev/shm` or tmpfs).
  * **[lib/sys/](#libsysmodulebash)** — Operating system and service lifecycle integration utilities.
    * [lib/sys/power.bash](#libsyspowerbash) — System suspend/resume event monitor with systemd-logind delay inhibitor.
  * **[lib/text/](#libtextmodulebash)** — Text processing, formatting, and string utilities.
    * [lib/text/format.bash](#libtextformatbash) — Human-readable byte and text formatting helpers.
  * **[lib/vcs/](#libvcsmodulebash)** — Version control system helpers and ignore-filter utilities.
    * [lib/vcs/git.bash](#libvcsgitbash) — Git repository root discovery and version describe suffix formatting.
    * [lib/vcs/ignore.bash](#libvcsignorebash) — Filter file path streams using active Version Control System ignore rules.

---

<a id="libshbash"></a>

## libsh.bash

Fast zero-fork GNU Bash 5.0+ library and module loader, tracker, and installer, and asset locator.

### Overview

Core LibSH library and module loader, dependency manager, introspector, and prefix installer.
Provides hierarchical library and module-directory importing (`libsh source`,
`libsh source -r|--recurse`), relative sibling loading (`libsh source --rel`,
`libsh locate --rel`), zero-boilerplate include guards (`libsh guard`),
circular dependency detection, zero-fork library and module discovery & shdoc introspection
(`libsh search`, `libsh doc|info`, `libsh status <target> -v`), dependency graph
inspection (`libsh list [.|sourced|loaded|paths|tree|all] ...`), live library
reloading (`libsh reload [--core|libsh|<lib>|--all]`), manifest-tracked
prefix installation (`libsh install`, `libsh uninstall`), and LIBSH_PATH asset finding,
and `-f|--fuzzy` and `-i|--ignore-case` `search`, and `-E|--regex` `locate` and `search`,
`version --min <target>` requirements declarations.
All subcommands accept options in any position before `--`.
Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
`source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).

### Index

* [libsh](#libsh)

<a id="libsh"></a>

#### libsh

Core LibSH library and module loader, asset locator, dependency manager, introspector, and installer dispatcher.
All subcommand flags are position-independent (accepted before or after positional arguments
up to `--`). Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
`source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).

| Subcommand | Options | Description |
| :--- | :--- | :--- |
| `source` (`.`) | `-r`, `--rel`, `-o` | Load libraries (`.bash` -> `.sh` fallback) or module directories (flat by default, recursive with `-r\|--recurse`, caller-relative with `--rel`, optional with `-o\|--optional\|--if-exists`). |
| `locate` | `-r`, `--rel`, `-f`, `-E`, `-i`, `-0` | Resolve an asset, module or library path across `LIBSH_PATH` (flat by default, recursive with `-r\|--recurse`, caller-relative with `--rel`); `-f\|--fuzzy` matches literal substrings, `-E\|--regex` matches POSIX ERE, `-i\|--ignore-case`, and `-0\|--null` for `xargs -0`. |
| `search` | `-r`, `-a`, `-A`, `-d`, `-v`, `-E`, `-i`, `-0` | Browse available libraries (and top-level modules in flat mode) across `LIBSH_PATH` respecting shadow precedence (`-r` recursive, `-a\|--all` includes `_*`, `-A\|--assets` includes non-shell assets, `-d\|--doc` shows `@brief`, `-v\|--verbose\|--full` shows shadows & functions, `-E\|--regex` POSIX ERE, `-0\|--null` NUL-delimited). |
| `doc` / `info` | `-r`, `-v`, `-a`, `-A`, `-0`, `--rel` | Print zero-fork `shdoc` metadata, `@brief` summary, load/asset state, and function list for `libsh`, a library, an allow-listed text asset (`etc/scannable-exts.conf`), or a module directory merged across `LIBSH_PATH` (`-r\|--recurse` traverses sub-modules, `-v\|--verbose\|--full` expands descriptions and signatures, `-a\|--all` includes `_*`, `-A\|--assets` includes assets, `-0\|--null` NUL-delimited). |
| `list` (`ls`) | `-r`, `-d`, `-v`, `-0` | Inspect loaded files in load order (`.`\|`sourced`), dependency edges (`tree`), or `LIBSH_PATH` origins and shadows (`paths`); accepts multiple subcommands or `all`, optional prefixes, `-d\|--doc`, and `-v\|--verbose\|--full`. |
| `status` | `-d`, `-v`, `-r`, `-a`, `-A`, `-0` | Print `LIBSH_*` runtime summary and loaded counts, or inspect specific libraries/modules/assets (load or `[asset]` state, `@version` / `<MOD>_VERSION`, path, `-d\|--doc` / `-v\|--verbose\|--full` origin, shadows & metadata, `-a\|--all`, `-A\|--assets`, `-0\|--null`). |
| `guard` | — | Zero-fork include guard placed at top of libraries (`libsh guard && return 0`). |
| `reload` | `--core`, `--all` | Hot-reload core (`--core`\|`libsh`), a single library (`<lib>`), or core followed by all loaded libraries (`--all`), setting `LIBSH_DIRTY=1`. |
| `install` | `--prefix`, `--destdir`, `-f`, `-n` | Install components (`all`, `core`, `zudio`, `fob`) into `--prefix` (default `~/.local`), tracking `.libsh-manifest` (including `etc/scannable-exts.conf`) and requiring `-f\|--force` on downgrades. |
| `uninstall` | `--prefix`, `--destdir`, `-q` | Remove installed files recorded in `.libsh-manifest` and prune empty directories. |
| `env` | — | Print machine-readable `LIBSH_VERSION`, `LIBSH_DIRTY`, `LIBSH_HOME`, and `LIBSH_PATH` `KEY=VALUE` lines. |
| `version` | `--min`, `--reqs` | Print `$LIBSH_VERSION` (or a library, module, or asset's version), assert and record a minimum required version (`libsh version --min <ver> [target]` / `libsh min-version <ver> [target]`), or list recorded requirements (`--reqs`). |
| `help` / `man` | `-v`, `-h` | Show grouped command overview (`help`), subcommand details (`help <cmd>` / `man <cmd>`), or full paged manual (`help -v` / `man`). |

##### Example

```bash
. /path/to/libsh.bash
, . core/msg core/trap shm/state
, . -r audio
worker_py="$(libsh locate audio/fob-bridge.py)"
, search -r -d
, doc core/msg
, info core/msg --full
, status core/msg -d
, reload core/msg
, list . -d
, ls paths
, list tree
, ls all
, status
, env
, install --prefix ~/.local core
, install -f --prefix ~/.local all
```

##### Arguments

* **$1** (string): Subcommand: `source` (`.`), `locate`, `search`, `doc` (`info`), `guard`, `reload`, `list` (`ls`), `install`, `uninstall`, `env`, `status`, `help`, `man`, or `version` (`min-version`, `--version`, `-V`).
* **...** (any): Subcommand flags (`-r|--recurse`, `--rel`, `-o|--optional|--if-exists`, `-f|--fuzzy`, `-E|--regex`, `-i|--ignore-case`, `-a|--all`, `-A|--assets`, `-d|--doc`, `-v|--verbose|--full`, `-0|--null`, `--min`, `--core`, `--all`, `--prefix`, `--destdir`, `-f|--force`, `-n|--dry-run`, `-q|--quiet`, `--help`, `--version`) and target arguments.

##### Exit codes

* **0**: Command succeeded (including `help`, `version`, and `-o` skipped targets).
* **1**: Invalid usage, unknown subcommand/option, interactive `--rel`, or downgrade refusal.
* **2**: Requested library, module directory, asset, search query, core file, or manifest not found.
* **3**: Circular dependency detected while sourcing libraries.
* **4**: Sourced library exited or returned non-zero during load.

##### Output on stdout

* Canonical file path for `locate`, library & function metadata for `doc`/`info`/`search`/`status`, version string for `version`, dependency output for `list`, runtime summary for `status`, `KEY=VALUE` pairs for `env`, or install/uninstall summary.

##### Output on stderr

* Usage hints, missing-library diagnostics, downgrade refusal errors, `libsh-env` redirect warnings, or circular dependency chains on error.

---

<a id="libaudiomodulebash"></a>

## audio/.module.bash

Unified Audio Control Bridge (`fob`, `zudio`) and PipeWire/Carla audio abstractions.

### Overview

<a id="core-architectural-decisions"></a>

#### Core Architectural Decisions

1. **Canonical Normalized Micro-Units (`0..1000000`):**
- Every logical parameter inside `fob` is represented as a 64-bit integer
in `[0..1000000]` (`0.000000` to `1.000000` scaled by 10^6), giving
sub-0.001 dB precision across `-20 dB..+20 dB` sweeps and high-resolution
motorized faders using pure Bash integer arithmetic (`lib/audio/scale.bash`).
- **Controller Drivers (`lib/audio/ctrl/*`):** Convert hardware units
(10-bit fader `0..1000`, 7-bit encoder, 32-bit OSC floats) into `0..1000000`
on input and back to hardware units on feedback.
- **Host Adapters (`lib/audio/host/*`):** Map `0..1000000` to target curves
(`vol.linear_carla` `0.0..1.27`, `vol.db_trim` `-20.0..20.0`, `pan.bipolar`
`-1.0..1.0`, `bool`, `enum_range`).

2. **Three-Bucket State Separation (`$STATE_DIR`):**
- `STATE_DIR="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-fob"` (`0700` tmpfs).
- **Bucket A — Mapping Config (Persistent + Atomic Hot-Reload):**
Three-tier YAML (`etc/fob-types.yml` -> `etc/fob-defaults.yml` ->
`~/.config/fob/config.yml`) compiled via `python3 lib/core/yaml-compile.py`
into `$STATE_DIR/config.compiled.bash` (`CFG_FLAT`, `CFG_SETTINGS`, etc.).
Keys prefixed with `_` (e.g., `_description`) are introspection metadata
and skipped during schema iteration (`[[ "$k" == _* ]] && continue`).
- **Bucket B — Logical Parameter State (`$STATE_DIR/state.env`):**
Authoritative normalized values (`master.vol=784000`, `master.pan=500000`,
`master.mute=0`, `fx.comp1=1`) flushed according to `state_flush`
(`discrete` on touch-release/button-press, `always`, or `exit`), and
optionally saved to `~/.local/state/fob/state.env` on clean exit when
`persist_across_reboots: true`.
- **Bucket C — Controller Hardware State (`$STATE_DIR/ctrl.<dev_id>.env` / RAM):**
Ephemeral per-device hardware latches (`fader_touched`, `fader_msb`, LED
bitmasks, connection flags) keyed by user alias (`fp1`, `fp2`) and bound
to persistent udev/sysfs hardware IDs (`usb-PreSonus_FaderPort-00`).

3. **Async Producers -> Synchronous Core (`$mux_fd`):**
- Background kernel-blocking producers write tagged lines (`CTRL <dev> ...`,
`HOST <id> ...`, `CMD ...`, `TICK ...`, `CFG ...`, `TIMER ...`) to `$mux_fd`.
- `_start_cfg_feeder` runs `inotifywait` and compiles/validates YAML in the
background, atomically swapping `config.compiled.tmp` -> `config.compiled.bash`
and emitting `CFG RELOAD` (or `CFG ERROR <reason>` without dropping state).
- Outbound MIDI/OSC writes dispatch through persistent `lib/audio/fob-bridge.py`
(`AUDIO_MIDI_SEND_FN` / `AUDIO_OSC_SEND_FN`) with zero per-event forks.

4. **Desktop Portability & `fob` / `zudio` Lifecycle:**
- Decoupled from desktop-specific D-Bus APIs; relies strictly on PipeWire/
WirePlumber (`wpctl`, `pw-cli`, `pw-link`), XDG Base Directories, and
FreeDesktop `.desktop` autostart.
- `fob --replace` (and `CMD quit`) signals an existing daemon to exit cleanly
before acquiring `$FOB_LOCK_FILE` (`flock`), streamlining dev-tree testing
alongside `~/.local/bin/fob` installs (note: disable systemd/desktop
auto-restart or stop the service when testing `--replace`).
- `zudio` acts as a pure CLI emitter & introspection tool (`list`, `tree`,
`dump`, `lint`, `surface reset`, Carla OSC discovery/CC auto-assign) with
discoverable numbered startup prompts when `fob` is offline.

<a id="verification--linting-example"></a>

#### Verification & Linting Example
```bash
python3 lib/core/yaml-compile.py --lint \
etc/fob-types.yml etc/fob-defaults.yml etc/fob-config-example.yml
```

---

<a id="libaudioaudiobash"></a>

## lib/audio/audio.bash

Carla MIDI control, PipeWire sink routing, and shared tmpfs audio state.

### Overview

Provides zero-subshell hardware device lookup (`dev2idx`), PipeWire/qpwgraph
sink routing (`select_hw_sink`), and atomic tmpfs-backed state getters/setters
for volume, stereo pan, mute, compressor1, and LSP A/B Tester channel selection.

Supports injectable outbound transport hooks (`AUDIO_MIDI_SEND_FN` and
`AUDIO_OSC_SEND_FN`) so long-lived daemons like `fob` can dispatch MIDI/OSC
through a persistent worker without per-event process forks.

### Index

* [audio_parse_param_norm](#audio-parse-param-norm)
* [audio_set_pipewire_mute](#audio-set-pipewire-mute)

<a id="audio-parse-param-norm"></a>

#### audio_parse_param_norm

Parse a raw CLI/MIDI value according to a YAML parameter's domain
and populate `<out_norm_var>` with its normalized value (`0..1000000`).

##### Arguments

* **$1** (string): Output variable name (`local -n`) for normalized value (`0..1000000`).
* **$2** (string): Logical parameter ID from `CFG_PARAMS` (e.g., `master.pan`).
* **$3** (string): Raw value (`0..127`, `on|off|toggle|0|1`, or enum index).
* **$4** (integer): Optional current normalized value (`0..1000000`) used for `toggle` (default: `0`).

##### Exit codes

* **0**: Normalized value stored in `<out_norm_var>`.
* **1**: Unknown parameter or invalid value for domain.

<a id="audio-set-pipewire-mute"></a>

#### audio_set_pipewire_mute

Set default PipeWire sink mute state (`0` unmuted, `1` muted) without blocking.

##### Arguments

* **$1** (integer): Mute bit (`0` or `1`).

##### Exit codes

* **0**: Dispatched to PipeWire.

---

<a id="libaudioctrlmodulebash"></a>

## audio/ctrl/.module.bash

Hardware-agnostic MIDI/OSC control surface drivers/ driver contract.

### Overview

A controller surface driver translates raw hardware streams (e.g., `aseqdump`
MIDI lines or OSC packets) into normalized semantic control events and renders
LED / motorized-fader feedback.

<a id="architectural-rules"></a>

#### Architectural Rules
- **Multi-Instance Safe (`$dev_id`):** Every driver entry point accepts the
configured surface alias (`$dev_id`, e.g., `fp1`, `fp2`) as `$1` and keys
all internal associative state arrays by `$dev_id` (e.g.,
`_fp_fader_touched["$dev_id"]`, `_fp_fader_msb["$dev_id"]`) so multiple
identical controllers bound by USB hardware path/serial never collide.
- **Zero Persistence Policy & Zero Host Coupling:** Drivers never write to
`state.env` and never reference Carla or PipeWire. High-frequency stream
deferral (`fader_touch` hold tracking and dirty-flag flushing) is managed
strictly in the upper routing layer (`bin/fob`).
- **Canonical Units (`0..1000000`):** Continuous inputs (`abs`) are emitted in
`[0..1000000]` micro-units; feedback receives `[0..1000000]` micro-units.

<a id="standard-5-function-driver-contract-ctrl-driver-"></a>

#### Standard 5-Function Driver Contract (`ctrl_<driver>_*`)
1. `ctrl_<driver>_init <dev_id>`
Runs USB/PipeWire keepalive and sends hardware initialization SysEx.
2. `ctrl_<driver>_reset <dev_id>`
Clears ephemeral latches (MSB bytes, touch state, LED cache) on disconnect.
3. `ctrl_<driver>_parse <dev_id> <raw_line>`
Parses one raw hardware event and invokes:
`fob_on_ctrl_event "<dev_id>" "<control_id>" "<kind>" "<value>"`
- `abs`  : continuous absolute position (`0..1000000`, e.g., `fader`)
- `gate` : touch/sensor state (`1` or `0`, e.g., `fader_touch`)
- `rel`  : relative encoder delta (`+1` or `-1`, e.g., `pan_encoder`)
- `btn`  : discrete button press/release (`1` or `0`, e.g., `btn_mute`)
4. `ctrl_<driver>_feedback <dev_id> <control_id> <norm_val>`
Renders physical LED state or motorized fader position via `AUDIO_MIDI_SEND_FN`.
5. `ctrl_<driver>_sync_all <dev_id>`
Re-pushes all active parameter states to the surface on connect/reconnect.

---

<a id="libaudioctrlfaderport-v1bash"></a>

## lib/audio/ctrl/faderport_v1.bash

Multi-instance PreSonus FaderPort Classic V1 hardware driver.

### Overview

Pure hardware abstraction layer for one or more PreSonus FaderPort Classic V1
control surfaces (`dev_id` = `fp1`, `fp2`, ...). Translates raw `aseqdump`
MIDI streams into normalized semantic control events (`fader`, `fader_touch`,
`pan_encoder`, `btn_*`) and renders LED / 10-bit motorized fader feedback.

Contains zero host (Carla/PipeWire) coupling and zero state persistence policy.

### Index

* [fob_on_ctrl_event](#fob-on-ctrl-event)
* [ctrl_fp_bind_port](#ctrl-fp-bind-port)
* [ctrl_fp_keepalive_usb_out](#ctrl-fp-keepalive-usb-out)
* [ctrl_fp_init](#ctrl-fp-init)
* [ctrl_fp_reset](#ctrl-fp-reset)
* [ctrl_fp_suspend](#ctrl-fp-suspend)
* [ctrl_fp_resume](#ctrl-fp-resume)
* [ctrl_fp_set_led_note](#ctrl-fp-set-led-note)
* [ctrl_fp_norm_to_fader_hex](#ctrl-fp-norm-to-fader-hex)
* [ctrl_fp_feedback](#ctrl-fp-feedback)
* [ctrl_fp_parse](#ctrl-fp-parse)

<a id="fob-on-ctrl-event"></a>

#### fob_on_ctrl_event

Default normalized control event callback (overridden by the upper-layer daemon router).

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).
* **$2** (string): Semantic control ID (`fader`, `fader_touch`, `pan_encoder`, `btn_*`).
* **$3** (string): Event mode (`abs`, `rel`, `gate`, `btn`).
* **$4** (int): Normalized value (`0..1000000` for `abs`, `-1|1` for `rel`, `0|1` for `gate`/`btn`).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-bind-port"></a>

#### ctrl_fp_bind_port

Register and bind an ALSA MIDI port name or client:port address to a surface instance ID.

##### Example

```bash
ctrl_fp_bind_port "fp1" "FaderPort"
```

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).
* **$2** (string): ALSA sequencer port name or address.

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-keepalive-usb-out"></a>

#### ctrl_fp_keepalive_usb_out

Keep PipeWire's USB-MIDI OUT stream awake for `<dev_id>` by linking `Midi Through Port-0` to its playback port.
Required so FaderPort LEDs, motor fader, and Native Mode SysEx initialization work reliably
whether Carla (host) is open or closed:
- On cold USB power-up, the PreSonus FaderPort Classic V1 boots into HUI mode (`Write` LED lit)
and ignores button/fader/pan events (emitting only CC 15 / CC 47 capacitive touch) until it
receives the Native Mode wake-up sequence (`91 00 64` + SysEx `F0 00 01 06 02 01 01 F7`).
- Under PipeWire, `Midi-Bridge:FaderPort MIDI 1 (playback)` leaves the underlying `snd-usb-audio`
USB-MIDI OUT URB stream closed (silently dropping outbound ALSA sequencer traffic) until at
least one PipeWire MIDI capture port is linked to it.
- PipeWire's `Midi-Bridge` ignores ALSA ports tagged `PORT_TYPE_APPLICATION`, so `fob-bridge.py`
exposes a silent `PORT_TYPE_MIDI_GENERIC` port (`fob-keepalive`) whose link keeps the USB-MIDI
OUT endpoint open continuously without leaked Carla CCs or kernel modprobe tweaks.
- Note: holding `Stop` ~2s -> `Output` enters Ableton LIVE/MCU mode (different note numbers);
holding `Stop` ~2s -> `Undo` exits back to normal mode.

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-init"></a>

#### ctrl_fp_init

Wake up the FaderPort Classic V1 Native Mode ADC (`91 00 64` + SysEx handshake) and clear all 24 LEDs.

##### Example

```bash
ctrl_fp_init "fp1"
```

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).

##### Exit codes

* **0**: Native Mode initialized and LED cache cleared.
* **1**: Unbound instance ID or MIDI send failure.

##### Output on stderr

* Error diagnostic if the bound ALSA port cannot be reached.

<a id="ctrl-fp-reset"></a>

#### ctrl_fp_reset

Reset ephemeral hardware latches (`_fp_touched`, `_fp_msb`, `_fp_hui_warned`) on USB disconnect.

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-suspend"></a>

#### ctrl_fp_suspend

Put <dev_id> into low-power/dark state prior to system suspend.
Note: PreSonus FaderPort Classic V1 lacks a dedicated SysEx sleep command, so
suspend clears all 24 LEDs and invalidates `_fp_led_cache` for clean resume.

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-resume"></a>

#### ctrl_fp_resume

Re-initialize <dev_id> after system resume if the hardware is still attached.

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).

##### Exit codes

* **0**: Surface awake and Native Mode re-initialized (or cleanly skipped if unplugged).

<a id="ctrl-fp-set-led-note"></a>

#### ctrl_fp_set_led_note

Set a raw FaderPort note LED (`0..23`) with per-bank bit-order reversal and duplicate-write suppression.

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).
* **$2** (int): Raw note number (`0..23`).
* **$3** (int): LED state (`1` = on, `0` = off; defaults to `0`).

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Warning if MIDI write fails.

<a id="ctrl-fp-norm-to-fader-hex"></a>

#### ctrl_fp_norm_to_fader_hex

Convert a normalized `[0..1000000]` micro-unit value into FaderPort 10-bit motor fader MIDI hex bytes (`B0 00 <msb> B0 20 <lsb>`).

##### Example

```bash
ctrl_fp_norm_to_fader_hex hex_bytes 500000
```

##### Arguments

* **$1** (string): Name of the caller variable (`local -n`) to populate with MIDI hex bytes.
* **$2** (int): Normalized value in `[0..1000000]` (clamped if out of range).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-feedback"></a>

#### ctrl_fp_feedback

Render upper-layer state feedback onto `<dev_id>` (moves motor fader when untouched, or toggles button LEDs).

##### Example

```bash
ctrl_fp_feedback "fp1" "fader" 750000
ctrl_fp_feedback "fp1" "btn_mute" 1
```

##### Arguments

* **$1** (string): Surface device instance ID (e.g. `fp1`).
* **$2** (string): Semantic control ID (`fader` or `btn_*`).
* **$3** (int): Normalized value (`0..1000000` for `fader`; `>0` = on, `0` = off for buttons).

##### Exit codes

* **0**: Always succeeds.

<a id="ctrl-fp-parse"></a>

#### ctrl_fp_parse

Parse one raw `aseqdump` MIDI line for `<dev_id>` and dispatch normalized events to `fob_on_ctrl_event`.

##### Example

```bash
ctrl_fp_parse "fp1" "$aseqdump_line"
```

##### Arguments

* **$1** (string): Surface instance ID (e.g. `fp1`).
* **$2** (string): Raw line read from `aseqdump`.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Warning if the unit is in HUI boot mode or emits an unmapped note.

---

<a id="libaudiofaderportbash"></a>

## lib/audio/faderport.bash

PreSonus FaderPort Classic V1 hardware control, LEDs, motor fader, and PipeWire USB-MIDI keepalive.

### Overview

Provides note/control lookup tables (`ctrl_notes`, `ctrl_note_toggles`), 10-bit
motor fader byte conversion (`_ctrl_vol_to_hex`), cached LED updates (`set_led`),
Native Mode initialization (`ctrl_init`), full 5-parameter state synchronization
(`ctrl_init_states`), and PipeWire USB-MIDI OUT keepalive (`_ctrl_keepalive_usb_out`).

---

<a id="libaudiohostmodulebash"></a>

## audio/host/.module.bash

Audio plugin host and system mixer adapter contract.

### Overview

A host adapter bridges canonical normalized micro-unit parameters (`0..1000000`)
with an audio plugin host or mixer backend (e.g., `carla_osc`, `pipewire_cli`).

<a id="architectural-rules"></a>

#### Architectural Rules
- **Multi-Instance Safe (`$host_id`):** Every entry point accepts the configured
host alias (`$host_id`, e.g., `carla`) as `$1` and keys internal state maps
by `$host_id` (`_carla_plugin_ids["${host_id}:${plugin_name}"]`).
- **Zero Controller Coupling:** Host adapters never reference FaderPort notes,
LEDs, or surface IDs; they emit normalized events via `fob_on_host_event`.
- **Naming Rule:** All `local -n` nameref variables follow `_audio_host_<lib>_<func>_<var>`.

<a id="standard-host-adapter-entry-points-host-driver-"></a>

#### Standard Host Adapter Entry Points (`host_<driver>_*`)
1. `host_<driver>_init <host_id> <osc_url> <listener_url> [carxp_path]`
Registers with the host and pre-populates plugin slot IDs from `.carxp` if available.
2. `host_<driver>_reset <host_id>`
Clears cached plugin slot IDs on host disconnect.
3. `host_<driver>_parse <host_id> <raw_line>`
Parses one inbound OSC callback line, updates plugin slot maps on `op=1`/`op=20`,
and invokes `fob_on_host_event "<host_id>" "<plugin_name>" "<target>" "<raw_float>"`.
4. `host_<driver>_send_param <host_id> <midi_port> <midi_ch_hex> <midi_cc_hex> <norm_val>`
Scales `norm_val` (`0..1000000`) to `0..127` and dispatches MIDI CC to the host.

---

<a id="libaudiohostcarla-oscbash"></a>

## lib/audio/host/carla_osc.bash

Multi-instance Carla OSC & MIDI-CC host adapter with generic .carxp slot resolution.

### Overview

Default inbound host parameter callback (overridden by daemon router).

### Index

* [fob_on_host_event](#fob-on-host-event)
* [host_carla_find_carxp](#host-carla-find-carxp)
* [host_carla_load_carxp](#host-carla-load-carxp)
* [host_carla_get_plugin_id](#host-carla-get-plugin-id)
* [host_carla_reset](#host-carla-reset)
* [host_carla_init](#host-carla-init)
* [host_carla_parse](#host-carla-parse)
* [host_carla_send_cc](#host-carla-send-cc)
* [host_carla_probe_live](#host-carla-probe-live)

<a id="fob-on-host-event"></a>

#### fob_on_host_event

Default inbound host parameter callback (overridden by daemon router).

##### Arguments

* **$1** (string): Host ID (e.g. `carla`).
* **$2** (string): Plugin name (e.g. `Stereo Balance Control`).
* **$3** (string): Semantic target (`host.volume`, `host.dry_wet`, `param:<idx>`).
* **$4** (string): Raw float value string from Carla.

<a id="host-carla-find-carxp"></a>

#### host_carla_find_carxp

Resolve active .carxp path from desktop entry if not explicitly provided.

<a id="host-carla-load-carxp"></a>

#### host_carla_load_carxp

Pre-populate plugin name <-> rack slot ID maps from a .carxp XML preset.
Provides immediate slot resolution when fob starts after Carla is already running.

##### Arguments

* **$1** (string): Host ID (e.g. `carla`).
* **$2** (string): Optional .carxp file path (auto-detected from carla.desktop if omitted).

<a id="host-carla-get-plugin-id"></a>

#### host_carla_get_plugin_id

Query a plugin's numeric rack slot ID by exact plugin name.

<a id="host-carla-reset"></a>

#### host_carla_reset

Clear cached slot maps for <host_id> on disconnect.

<a id="host-carla-init"></a>

#### host_carla_init

Initialize host connection: load .carxp slot fallback and send OSC /register.

<a id="host-carla-parse"></a>

#### host_carla_parse

Parse one inbound oscdump line for <host_id> and dispatch normalized events.

<a id="host-carla-send-cc"></a>

#### host_carla_send_cc

Send a canonical [0..1000000] value to a Carla MIDI-mapped control as 7-bit CC.

<a id="host-carla-probe-live"></a>

#### host_carla_probe_live

Probe a running Carla OSC server for live plugin slots, parameter values, and MIDI CC/Channel mappings.

##### Arguments

* **$1** (string): Carla OSC URL (e.g. `osc.tcp://127.0.0.1:22752`).

##### Exit codes

* **0**: Carla responded cleanly.
* **1**: Connection failed or Carla is not running.

##### Output on stdout

* Tab-separated lines (`PLUGIN`, `PARAM`, `MIDI`).

---

<a id="libaudiopwbash"></a>

## lib/audio/pw.bash

Zero-subshell PipeWire & WirePlumber node, port, and metadata helpers.

### Overview

Pure-Bash stream parsing utilities for inspecting and routing PipeWire audio
and MIDI graphs (`get_hardware_sink_id`, `carla_check_port`, `get_carla_sink_id`,
`pw_link_nodes`, `pw_nodes_linked`, `set_default_sink_by_id`,
`set_default_sink_by_node_name`, and `pw_get_default_sink`) using `pw-cli`,
`pw-link`, `pw-metadata`, and `wpctl` without `grep`/`awk`/`sed` forks.

### Index

* [get_hardware_sink_id](#get-hardware-sink-id)
* [carla_check_port](#carla-check-port)
* [get_carla_sink_id](#get-carla-sink-id)
* [pw_link_nodes](#pw-link-nodes)
* [set_default_sink_by_id](#set-default-sink-by-id)
* [set_default_sink_by_node_name](#set-default-sink-by-node-name)
* [pw_nodes_linked](#pw-nodes-linked)
* [pw_get_default_sink](#pw-get-default-sink)

<a id="get-hardware-sink-id"></a>

#### get_hardware_sink_id

Resolve the PipeWire node ID of the first hardware `Audio/Sink` matching an optional filter.

##### Arguments

* **$1** (string): Name of the caller variable (`local -n`) to populate with the sink node ID.
* **$2** (string): Optional substring filter matched against `pw-cli ls Node` properties.

##### Exit codes

* **0**: Matching hardware sink found.
* **1**: No matching hardware sink found.

<a id="carla-check-port"></a>

#### carla_check_port

Check whether `Carla:events-in` is active and ensure `Midi-Bridge:Midi Through Port-0 (capture)` is linked.
Uses `pw-link -i` because `port.alias` vs `port.name` in `pw-cli ls Port` varies across PipeWire versions.

##### Exit codes

* **0**: Carla MIDI input port is active.
* **1**: Carla MIDI input port not found (`_CARLA_SINK_ID` cleared).

<a id="get-carla-sink-id"></a>

#### get_carla_sink_id

Resolve the PipeWire node ID of Carla's virtual `Audio/Sink` (`$CARLA_SINK`, default `carla-virtual-sink`).

##### Arguments

* **$1** (string): Name of the caller variable (`local -n`) to populate with the sink node ID.

##### Exit codes

* **0**: Carla virtual sink found.
* **1**: Carla virtual sink not found.

<a id="pw-link-nodes"></a>

#### pw_link_nodes

Connect (or disconnect with `-d`) all matching channel/port pairs between two PipeWire nodes.

##### Arguments

* **$1** (string): Optional `-d` flag to disconnect ports instead of linking, or `<out_node_id>`.
* **$2** (string): Output node ID (when `-d` is passed) or input node ID.
* **$3** (string): Input node ID (when `-d` is passed).

##### Exit codes

* **0**: At least one port pair was linked or unlinked.
* **1**: Missing arguments or no matching ports linked.

<a id="set-default-sink-by-id"></a>

#### set_default_sink_by_id

Set the default WirePlumber audio sink by numeric node ID.

##### Arguments

* **$1** (string): PipeWire/WirePlumber numeric sink ID.

##### Exit codes

* **0**: Default sink updated.
* **1**: Missing sink ID or `wpctl` failure.

<a id="set-default-sink-by-node-name"></a>

#### set_default_sink_by_node_name

Set `default.configured.audio.sink` in PipeWire metadata by node name.

##### Arguments

* **$1** (string): PipeWire `node.name` string.

##### Exit codes

* **0**: Metadata updated.
* **1**: Missing node name or `pw-metadata` failure.

<a id="pw-nodes-linked"></a>

#### pw_nodes_linked

Check whether at least `<min_links>` (default `1`) active links exist from `<out_node_id>` to `<in_node_id>`.

##### Arguments

* **$1** (string): Optional `-c <min_links>` minimum link count flag, or `<out_node_id>`.
* **$2** (string): Minimum link count, or `<in_node_id>`.

##### Exit codes

* **0**: Required number of links exist.
* **1**: Fewer links than required or invalid arguments.

<a id="pw-get-default-sink"></a>

#### pw_get_default_sink

Retrieve the currently active `default.audio.sink` node name from PipeWire metadata.

##### Arguments

* **$1** (string): Name of the caller variable (`local -n`) to populate with the sink node name.

##### Exit codes

* **0**: Default sink name retrieved.
* **1**: `default.audio.sink` entry not found in `pw-metadata 0`.

---

<a id="libaudioscalebash"></a>

## lib/audio/scale.bash

Zero-subshell fixed-point curve scaling between canonical micro-units (0..1000000) and host/controller domains.

### Overview

Architectural Contract:
- All logical parameter state inside `fob` is stored in canonical normalized
integer micro-units (`0..1000000`, representing `0.000000` to `1.000000`).
- Controller drivers convert hardware units (e.g., 10-bit fader `0..1000`,
7-bit CC `0..127`) into `0..1000000` on input, and back on feedback.
- Host adapters convert `0..1000000` into target parameter domains (e.g.,
Carla rack gain `0.0..1.27`, dB trim `-20.0..20.0`, bipolar pan `-1.0..1.0`,
or boolean/enum values) using descriptor fields from `etc/fob-types.yml`.
- All functions populate a caller variable via `local -n` with zero forks.

### Index

* [scale_float_to_micros](#scale-float-to-micros)
* [scale_micros_to_float](#scale-micros-to-float)
* [scale_to_norm](#scale-to-norm)
* [scale_from_norm](#scale-from-norm)

<a id="scale-float-to-micros"></a>

#### scale_float_to_micros

Parse a signed decimal float string (e.g. "-20.0", "1.27") into signed micro-units (x 10^6).

##### Arguments

* **$1** (string): Name of output variable (`local -n`).
* **$2** (string): Decimal number string.

<a id="scale-micros-to-float"></a>

#### scale_micros_to_float

Format signed micro-units (x 10^6) as a 6-decimal float string (e.g. -500000 -> "-0.500000").

##### Arguments

* **$1** (string): Name of output variable (`local -n`).
* **$2** (int): Signed micro-units.

<a id="scale-to-norm"></a>

#### scale_to_norm

Convert a raw float/int domain value into canonical normalized micro-units (0..1000000).

##### Arguments

* **$1** (string): Name of output variable (`local -n`).
* **$2** (string): Curve/domain type: `linear` | `bool` | `enum_range`.
* **$3** (string): Domain minimum (float for `linear`, int for `enum_range`, ignored for `bool`).
* **$4** (string): Domain maximum (float for `linear`, int for `enum_range`, ignored for `bool`).
* **$5** (string): Raw input value.
* **$6** (string): Optional `invert=1` flag for `bool` domains (default `0`).

<a id="scale-from-norm"></a>

#### scale_from_norm

Convert canonical normalized micro-units (0..1000000) into a target domain value.

##### Arguments

* **$1** (string): Name of output variable (`local -n`).
* **$2** (string): Curve/domain type: `linear` | `bool` | `enum_range` | `midi_7bit` | `midi_10bit`.
* **$3** (string): Domain minimum (float/int; ignored for `bool`, `midi_7bit`, `midi_10bit`).
* **$4** (string): Domain maximum (float/int; ignored for `bool`, `midi_7bit`, `midi_10bit`).
* **$5** (int): Canonical normalized value (`0..1000000`).
* **$6** (string): Optional `invert=1` flag for `bool` domains (default `0`).

---

<a id="libaudiosurfacebash"></a>

## lib/audio/surface.bash

Surface button interaction state machine, multi-button chords, and layer router.

### Overview

Translates raw normalized control events (`fader`, `fader_touch`, `pan_encoder`,
`btn_*`) from `ctrl_<driver>_parse` into bound parameter operations, user shell
commands, and layer transitions according to compiled YAML bindings (`CFG_FLAT`).

Supported button modes (defined in `etc/fob-types.yml`):
- `off`, `momentary`, `toggle`, `hold_toggle`, `timed_hold`, `ramped`
- `double_click`, `triple_click`, `double_hold`, `triple_hold`
- `layer_shift`, `layer_select` (with long-press reset to layer 0)
- Multi-button `combo` chords (e.g., `[btn_shift, btn_output]`)

### Index

* [surface_reset](#surface-reset)
* [fob_exec_binding](#fob-exec-binding)
* [surface_on_timer](#surface-on-timer)
* [surface_on_event](#surface-on-event)

<a id="surface-reset"></a>

#### surface_reset

Reset all ephemeral button/layer state for <dev_id> (called on connect/disconnect).

<a id="fob-exec-binding"></a>

#### fob_exec_binding

Dispatch a resolved binding action to the daemon's action executor.
Override `fob_exec_binding` in `bin/fob` to apply parameter changes or commands.

<a id="surface-on-timer"></a>

#### surface_on_timer

Process an expired timer token emitted from `$mux_fd` (`TIMER <token>`).

<a id="surface-on-event"></a>

#### surface_on_event

Process a normalized control event from `ctrl_<driver>_parse`.

##### Arguments

* **$1** (string): Surface ID (`fp1`).
* **$2** (string): Control ID (`fader`, `fader_touch`, `pan_encoder`, `btn_*`).
* **$3** (string): Event kind (`abs`, `rel`, `gate`, `btn`).
* **$4** (int): Normalized value.
* **$5** (string): Optional resolved binding mode (defaults to `direct`/`step`/`hold`/`toggle` lookup).

---

<a id="libcoremodulebash"></a>

## core/.module.bash

Core runtime primitives for messaging, traps, locking, events, versioning, and configuration.

### Overview

Universal foundational libraries for structured diagnostic output (`core/msg`),
LIFO exit and signal trap chaining (`core/trap`), single-instance advisory locks (`core/lock`),
kernel-scheduled multiplexed event loops (`core/event`), semantic version comparison (`core/semver`),
and layered YAML configuration (`core/yaml`).

---

<a id="libcoreeventbash"></a>

## lib/core/event.bash

Zero-polling multiplexed event loop and background feeder manager.

### Overview

Provides an anonymous kernel-scheduled FIFO multiplexer (`EVENT_MUX_RFD` /
`EVENT_MUX_WFD`), background feeder lifecycle helpers (`event_spawn_feeder`),
periodic tick generators (`event_spawn_tick`), and one-shot delayed timers
(`event_timer`), with automatic LIFO teardown via `core/trap`.

### Index

* [event_mux_close](#event-mux-close)
* [event_mux_open](#event-mux-open)
* [event_spawn_feeder](#event-spawn-feeder)
* [event_spawn_tick](#event-spawn-tick)
* [event_timer](#event-timer)
* [event_read](#event-read)

<a id="event-mux-close"></a>

#### event_mux_close

Stop all registered event feeders and close the multiplexed event stream FDs.

##### Exit codes

* **0**: Always succeeds.

<a id="event-mux-open"></a>

#### event_mux_open

Open an anonymous kernel-scheduled FIFO pair (`EVENT_MUX_RFD` and `EVENT_MUX_WFD`).
Automatically registers `event_mux_close` on `trap_on_exit`.

##### Example

```bash
event_mux_open
while event_read tag payload; do ...; done
```

##### Arguments

* **$1** (string): Optional runtime directory override (defaults to `${XDG_RUNTIME_DIR:-/dev/shm}`).

##### Exit codes

* **0**: Multiplexed pipe opened and registered for cleanup.
* **1**: Failed to create or open the anonymous FIFO.

<a id="event-spawn-feeder"></a>

#### event_spawn_feeder

Spawn an exported shell function as a tracked background feeder writing to `EVENT_MUX_WFD`.
Closes `${lock_fd}` in the child if present so single-instance flock descriptors are never inherited.

##### Example

```bash
export -f _my_feeder
event_spawn_feeder "myapp:host" _my_feeder "$LISTENER_PORT"
```

##### Arguments

* **$1** (string): Process label shown in `ps` (`$0` of the spawned `bash -c` worker, e.g. `fob:host`).
* **$2** (string): Exported shell function name to execute; receives `$EVENT_MUX_WFD` as `$1`, followed by remaining args.
* **...** (any): Additional arguments forwarded to `<fn>`.

##### Exit codes

* **0**: Feeder started and PID recorded.
* **1**: `EVENT_MUX_WFD` not open or missing function name.

<a id="event-spawn-tick"></a>

#### event_spawn_tick

Start a low-frequency periodic timer feeder emitting `<tag> <payload>` lines.

##### Example

```bash
event_spawn_tick "fob:tick" 2 "TICK" "check"
```

##### Arguments

* **$1** (string): Process label shown in `ps` (e.g. `fob:tick`).
* **$2** (string): Sleep interval in seconds (integer or float, e.g. `2` or `0.5`).
* **$3** (string): Event tag (defaults to `TICK`).
* **$4** (string): Event payload (defaults to `check`).

##### Exit codes

* **0**: Tick feeder started.

<a id="event-timer"></a>

#### event_timer

Schedule a one-shot non-blocking timer emitting `TIMER <token>` onto `EVENT_MUX_WFD`.

##### Example

```bash
event_timer 0.35 "fp1:btn_shift:hold"
```

##### Arguments

* **$1** (string): Delay in seconds (integer or float).
* **$2** (string): Opaque timer token returned as `$payload` when `tag == TIMER`.

##### Exit codes

* **0**: Timer scheduled.

<a id="event-read"></a>

#### event_read

Read the next `<tag> <payload>` event from `EVENT_MUX_RFD` (blocks in kernel with 0% CPU).

##### Example

```bash
while event_read tag payload; do
    case "$tag" in ... esac
done
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the event tag.
* **$2** (string): Name of caller variable (`local -n`) to receive the remainder of the line as payload.

##### Exit codes

* **0**: Event read successfully.
* **1**: EOF or `EVENT_MUX_RFD` closed.

---

<a id="libcorelockbash"></a>

## lib/core/lock.bash

Single-instance advisory file locking (`flock`) with optional `--replace` handoff.

### Overview

Provides non-blocking single-instance locking (`lock_acquire`) with optional
graceful replacement of an existing running instance via a control FIFO or PID
signal, automatic LIFO cleanup via `core/trap` (`lock_release`), and child-process
descriptor hygiene (`lock_close_inherited`).

### Index

* [lock_close_inherited](#lock-close-inherited)
* [lock_release](#lock-release)
* [lock_acquire](#lock-acquire)

<a id="lock-close-inherited"></a>

#### lock_close_inherited

Close any inherited lock file descriptor inside a forked child or subshell.

##### Exit codes

* **0**: Always succeeds.

<a id="lock-release"></a>

#### lock_release

Release the active advisory lock and close `LIBSH_LOCK_FD`.

##### Exit codes

* **0**: Always succeeds.

<a id="lock-acquire"></a>

#### lock_acquire

Acquire an exclusive non-blocking single-instance lock on `<lock_file>`.
When `replace=1` and `<lock_file>` is already held, optionally sends `<quit_cmd>`
to `<cmd_fifo>` (or `SIGTERM` to the recorded holder PID) and waits up to
`<wait_steps> * 0.05s` for the previous instance to release the lock.
Writes the current PID (`$$`) into `<lock_file>` once acquired and registers
`lock_release` via `trap_on_exit`.

##### Example

```bash
lock_acquire "$FOB_LOCK_FILE" "$opt_replace" "$FOB_CMD_FIFO" "quit"
```

##### Arguments

* **$1** (string): Path to the lock file.
* **$2** (int): Set to `1` to request graceful replacement of an existing instance (default `0`).
* **$3** (string): Optional control FIFO path to send `<quit_cmd>` to when `replace=1`.
* **$4** (string): Command string written to `<cmd_fifo>` on replace (default `"quit"`).
* **$5** (int): Maximum `0.05s` polling iterations to wait for handoff (default `40`, i.e. 2.0s).

##### Exit codes

* **0**: Exclusive lock acquired and PID written.
* **1**: Missing `<lock_file>` argument.

##### Output on stderr

* Fatal diagnostic if `<lock_file>` cannot be opened or is already locked.

---

<a id="libcoremsgbash"></a>

## lib/core/msg.bash

Stream-aware, theme-adaptive structured message output.

### Overview

Provides zero-subshell diagnostic logging (`msg_info`, `msg_warn`, `msg_error`,
`msg_debug`, `msg_cmd`) with consistent 7-column prefix alignment, usage
formatting (`msg_usage`), plain output (`msg_text`), and clean fatal termination
(`msg_fatal -e <0-255>`). Resolves dark/light 16-color ANSI themes via
`MSG_THEME` ("light"|"dark") > `COLORFGBG` > "dark", and color activation via
`FORCE_COLOR=1` > `NO_COLOR` > stream-aware TTY checks (fd 2 for diagnostics,
fd 1 for `msg_usage`).

### Index

* [msg_fatal](#msg-fatal)
* [msg_error](#msg-error)
* [msg_warn](#msg-warn)
* [msg_info](#msg-info)
* [msg_debug](#msg-debug)
* [msg_cmd](#msg-cmd)
* [msg_usage](#msg-usage)
* [msg_text](#msg-text)

<a id="msg-fatal"></a>

#### msg_fatal

Print a fatal error message to stderr and terminate the process.

##### Example

```bash
msg_fatal "Config file missing:" "/etc/app.conf"
msg_fatal -e 91 "Write failed:" "$target_file"
```

##### Arguments

* **$1** (string): Optional `-e <0-255>` exit code flag, or the primary message prefix.
* **$2** (string): Highlighted message token (or exit code if `$1` is `-e`).
* **...** (string): Additional trailing message tokens.

##### Exit codes

* **1**: Default exit status when `-e` is omitted or invalid.
* 0-**255**: Custom exit status when specified via `-e <code>`.

##### Output on stderr

* Formatted `FATAL:` diagnostic line.

<a id="msg-error"></a>

#### msg_error

Print a recoverable error message to stderr without exiting.

##### Example

```bash
msg_error "Invalid port:" "$port"
```

##### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Formatted `ERROR:` diagnostic line.

<a id="msg-warn"></a>

#### msg_warn

Print a warning message to stderr.

##### Example

```bash
msg_warn "Using fallback directory:" "/tmp"
```

##### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Formatted `WARN:` diagnostic line.

<a id="msg-info"></a>

#### msg_info

Print an informational message to stderr.

##### Example

```bash
msg_info "Starting service" "v1.0"
```

##### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Formatted `INFO:` diagnostic line.

<a id="msg-debug"></a>

#### msg_debug

Print a debug message to stderr when `DEBUG=1` is set.

##### Example

```bash
DEBUG=1 msg_debug "Resolved path:" "$target"
```

##### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Formatted `DEBUG:` diagnostic line when `DEBUG=1`.

<a id="msg-cmd"></a>

#### msg_cmd

Print a command execution trace line to stderr.

##### Example

```bash
msg_cmd "ffmpeg" -i input.wav output.flac
```

##### Arguments

* **$1** (string): Command or binary name (highlighted).
* **...** (string): Command arguments.

##### Exit codes

* **0**: Always succeeds.

##### Output on stderr

* Formatted `CMD:` trace line.

<a id="msg-usage"></a>

#### msg_usage

Print a formatted command usage line to stdout.

##### Example

```bash
msg_usage "Usage:" "$APP_NAME" "{start|stop}"
```

##### Arguments

* **$1** (string): Leading label (e.g., `Usage:`).
* **$2** (string): Highlighted program or command name.
* **...** (string): Syntax specification tokens.

##### Exit codes

* **0**: Always succeeds.

##### Output on stdout

* Formatted usage string (colored when stdout is a TTY).

<a id="msg-text"></a>

#### msg_text

Print plain text to stdout without ANSI prefixes.

##### Example

```bash
msg_text "Operation completed."
```

##### Arguments

* **...** (string): Text tokens joined by spaces (or one line per argument if using `"$@"`).

##### Exit codes

* **0**: Always succeeds.

##### Output on stdout

* Plain text line.

---

<a id="libcoresemverbash"></a>

## lib/core/semver.bash

Version comparison and validation helpers (`sort -V` / semver semantics).

### Overview

Provides predicates (`semver_lt`, `semver_le`, `semver_gt`, `semver_ge`,
`semver_eq`), three-way comparison (`semver_cmp`), and version format validation
(`semver_is_valid`) for dotted version strings and pre-release tags.

### Index

* [semver_is_valid](#semver-is-valid)
* [semver_eq](#semver-eq)
* [semver_lt](#semver-lt)
* [semver_le](#semver-le)
* [semver_gt](#semver-gt)
* [semver_ge](#semver-ge)
* [semver_cmp](#semver-cmp)

<a id="semver-is-valid"></a>

#### semver_is_valid

Return 0 if `<ver>` is a non-empty dotted version string (with optional `v` prefix or `-pre`/`+build` suffix).

##### Example

```bash
semver_is_valid "0.4.11" && echo "valid"
```

##### Arguments

* **$1** (string): Version string to validate.

##### Exit codes

* **0**: Valid version string.
* **1**: Empty or malformed version string.

<a id="semver-eq"></a>

#### semver_eq

Return 0 if `$1 == $2` (ignoring optional leading `v` prefix).

##### Arguments

* **$1** (string): First version string.
* **$2** (string): Second version string.

##### Exit codes

* **0**: Versions are equal.
* **1**: Versions differ.

<a id="semver-lt"></a>

#### semver_lt

Return 0 if `$1 < $2` according to natural version sort (`sort -V`).

##### Arguments

* **$1** (string): First version string.
* **$2** (string): Second version string.

##### Exit codes

* **0**: `$1` is strictly less than `$2`.
* **1**: `$1` is greater than or equal to `$2`.

<a id="semver-le"></a>

#### semver_le

Return 0 if `$1 <= $2`.

##### Arguments

* **$1** (string): First version string.
* **$2** (string): Second version string.

##### Exit codes

* **0**: `$1` is less than or equal to `$2`.
* **1**: `$1` is strictly greater than `$2`.

<a id="semver-gt"></a>

#### semver_gt

Return 0 if `$1 > $2` according to natural version sort (`sort -V`).

##### Arguments

* **$1** (string): First version string.
* **$2** (string): Second version string.

##### Exit codes

* **0**: `$1` is strictly greater than `$2`.
* **1**: `$1` is less than or equal to `$2`.

<a id="semver-ge"></a>

#### semver_ge

Return 0 if `$1 >= $2`.

##### Arguments

* **$1** (string): First version string.
* **$2** (string): Second version string.

##### Exit codes

* **0**: `$1` is greater than or equal to `$2`.
* **1**: `$1` is strictly less than `$2`.

<a id="semver-cmp"></a>

#### semver_cmp

Three-way version comparison populating `<out_var>` with `-1` (`$2 < $3`), `0` (`$2 == $3`), or `1` (`$2 > $3`).

##### Example

```bash
semver_cmp cmp "0.4.10" "0.4.11"   # cmp=-1
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive `-1`, `0`, or `1`.
* **$2** (string): First version string.
* **$3** (string): Second version string.

##### Exit codes

* **0**: Comparison completed.

---

<a id="libcoretrapbash"></a>

## lib/core/trap.bash

Composable LIFO EXIT cleanup stack with INT/TERM signal forwarding.

### Overview

Allows multiple modules and scripts to register teardown functions safely
without overwriting earlier `trap ... EXIT` handlers. Executes callbacks
in reverse registration (LIFO) order, preserves the script's original exit
code, and forwards `INT` (130) and `TERM` (143) signals through the stack.

### Index

* [trap_init](#trap-init)
* [trap_on_exit](#trap-on-exit)

<a id="trap-init"></a>

#### trap_init

Install unified `EXIT`, `INT`, and `TERM` traps once (called automatically by `trap_on_exit`).
Subshell safe: In Bash, subshells inherit _TRAP_INSTALLED=1 while resetting
signal traps to default. Checking trap -p EXIT ensures trap_on_exit works
inside subshells too.

> Note: `trap_init` resets `_TRAP_EXIT_STACK=()`, which prevents a subshell from accidentally running parent cleanup callbacks when a subshell re-installs `trap_init`.

##### Exit codes

* **0**: Always succeeds.

<a id="trap-on-exit"></a>

#### trap_on_exit

Register a cleanup function to execute on script exit in LIFO order.

##### Example

```bash
cleanup_tmp() { rm -rf -- "$TMP_DIR"; }
trap_on_exit cleanup_tmp
```

##### Arguments

* **$1** (string): Name of an existing shell function to invoke during teardown.

##### Exit codes

* **0**: Callback registered successfully.
* **1**: Missing or empty function name argument.

##### Output on stderr

* Error diagnostic if `$1` is empty or invalid.

---

<a id="libcoreyamlbash"></a>

## lib/core/yaml.bash

Layered YAML-to-Bash compiler and mtime-cached config loader.

### Overview

Compiles one or more YAML files (merged left-to-right; later definitions
override earlier ones) via `lib/core/yaml-compile.py` into sourceable GNU
Bash associative arrays (`CFG_FLAT`, `CFG_SETTINGS`, etc.).

### Index

* [yaml_lint](#yaml-lint)
* [yaml_compile](#yaml-compile)
* [yaml_load](#yaml-load)

<a id="yaml-lint"></a>

#### yaml_lint

Validate syntax and schema rules across one or more layered YAML files.

##### Arguments

* **...** (string): One or more YAML file paths (merged left-to-right).

##### Exit codes

* **0**: Valid YAML and schema.
* **1**: Parse or schema validation error.

<a id="yaml-compile"></a>

#### yaml_compile

Compile layered YAML files into an atomic sourceable Bash file.

##### Arguments

* **$1** (string): Destination `.bash` file path.
* **...** (string): One or more YAML file paths (merged left-to-right).

<a id="yaml-load"></a>

#### yaml_load

Load layered YAML configs via an mtime-cached compiled Bash file.
Recompiles only when any source YAML or the compiler script is newer than `$cache_file`.

##### Arguments

* **$1** (string): Cache `.bash` path (e.g., `$STATE_DIR/config.compiled.bash`).
* **...** (string): One or more YAML file paths (merged left-to-right).

---

<a id="libfsmodulebash"></a>

## fs/.module.bash

Filesystem path canonicalization, inspection, and traversal utilities.

### Overview

Zero-subshell-on-fast-path helpers for canonical path resolution,
component splitting, upward project-root discovery, and containment checks (`fs/path`).

---

<a id="libfspathbash"></a>

## lib/fs/path.bash

Zero-subshell-on-fast-path canonical path resolution and filesystem path helpers.

### Overview

Provides hostile-shell-safe (`CDPATH`, leading `-*`, symlinks) path canonicalization
(`path_resolve`), pure-Bash component extraction (`path_dir`, `path_base`,
`path_ext`, `path_stem`, `path_join`), upward marker traversal (`path_walk_up`),
and directory containment predicates (`path_is_within`).

### Index

* [path_resolve](#path-resolve)
* [path_dir](#path-dir)
* [path_base](#path-base)
* [path_ext](#path-ext)
* [path_stem](#path-stem)
* [path_join](#path-join)
* [path_walk_up](#path-walk-up)
* [path_is_within](#path-is-within)

<a id="path-resolve"></a>

#### path_resolve

Populate `<out_var>` with the canonical physical path of `<path>`,
resolving symlinks, `.`/`..` segments, and leading `-*` names safely.
Executes with zero forks when `<path>` is already an un-symlinked canonical path.

##### Example

```bash
path_resolve canon_file "./../lib/../lib/core/msg.bash"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the canonical path.
* **$2** (string): File or directory path to resolve.

##### Exit codes

* **0**: Path resolved into `<out_var>`.
* **1**: Empty path or parent directory cannot be resolved.

<a id="path-dir"></a>

#### path_dir

Populate `<out_var>` with the directory portion of `<path>` (pure-Bash `dirname`).

##### Example

```bash
path_dir parent "/usr/local/bin/fob"   # parent="/usr/local/bin"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the directory path.
* **$2** (string): Input path.

##### Exit codes

* **0**: Always succeeds.

<a id="path-base"></a>

#### path_base

Populate `<out_var>` with the final filename component of `<path>` (pure-Bash `basename`).

##### Example

```bash
path_base name "/usr/local/bin/fob/"   # name="fob"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the basename.
* **$2** (string): Input path.

##### Exit codes

* **0**: Always succeeds.

<a id="path-ext"></a>

#### path_ext

Populate `<out_var>` with the file extension including leading dot (e.g. `.bash`),
or empty string for extensionless files and dotfiles (e.g. `.bashrc`, `Makefile`).

##### Example

```bash
path_ext ext "lib/core/msg.bash"   # ext=".bash"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the extension.
* **$2** (string): Input path.

##### Exit codes

* **0**: Always succeeds.

<a id="path-stem"></a>

#### path_stem

Populate `<out_var>` with the basename of `<path>` without its final extension.

##### Example

```bash
path_stem stem "lib/core/msg.bash"   # stem="msg"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the stem.
* **$2** (string): Input path.

##### Exit codes

* **0**: Always succeeds.

<a id="path-join"></a>

#### path_join

Safely join `<base>` and one or more `<segment>` arguments into `<out_var>`
without duplicate `/` separators (resets to `<segment>` if a segment starts with `/`).

##### Example

```bash
path_join full "/usr/local/" "share/libsh/" "libsh.bash"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the joined path.
* **$2** (string): Base path.
* **...** (string): Additional path segments.

##### Exit codes

* **0**: Always succeeds.

<a id="path-walk-up"></a>

#### path_walk_up

Walk upward from `<start_dir>` to `/` looking for `<dir>/<marker_relpath>`,
populating `<out_var>` with the matching canonical directory.

##### Example

```bash
path_walk_up proj_root "$PWD" "libsh.bash"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the matching directory.
* **$2** (string): Starting directory path (defaults to `$PWD`).
* **$3** (string): Relative file or directory marker to test at each ancestor.

##### Exit codes

* **0**: Matching ancestor directory found and stored in `<out_var>`.
* **1**: Marker not found before reaching `/` or invalid starting directory.

<a id="path-is-within"></a>

#### path_is_within

Return 0 if canonical `<child_path>` resides within (or equals) canonical `<parent_dir>`.

##### Example

```bash
path_is_within "$target_file" "$SANDBOX" && rm -rf -- "$target_file"
```

##### Arguments

* **$1** (string): Candidate child path.
* **$2** (string): Parent directory boundary.

##### Exit codes

* **0**: `<child_path>` is inside or equal to `<parent_dir>`.
* **1**: `<child_path>` is outside `<parent_dir>` or cannot be resolved.

---

<a id="libshmmodulebash"></a>

## shm/.module.bash

Shared-memory and low-latency state persistence helpers.

### Overview

Atomic file and `/dev/shm` state read/write primitives (`shm/state`).

---

<a id="libshmstatebash"></a>

## lib/shm/state.bash

Atomic file-backed state persistence (designed for `/dev/shm` or tmpfs).

### Overview

Provides lightweight key-free state file helpers (`shm_state_get` and `shm_state_set`)
with zero subshells on normal reads, using temporary file creation and atomic
rename so concurrent readers never observe half-written state files.

### Index

* [shm_state_get](#shm-state-get)
* [shm_state_set](#shm-state-set)

<a id="shm-state-get"></a>

#### shm_state_get

Read a state file into a caller nameref variable with zero subshells on normal reads,
initializing with a default value if the file is missing or empty.

##### Example

```bash
shm_state_get current_vol "/dev/shm/zudio.vol" "0.75"
```

##### Arguments

* **$1** (string): Name of the caller variable to populate
* **$2** (string): Path to the state file.
* **$3** (string): Default value written and returned if the file does not exist or is empty.

##### Exit codes

* **0**: State value retrieved or initialized successfully.
* **1**: Invalid arguments or nameref collision.

##### Output on stderr

* Error diagnostic on invalid argument count or colliding nameref name.

<a id="shm-state-set"></a>

#### shm_state_set

Atomically write a value to a state file via temp-file rename (safe for concurrent readers in tmpfs).

##### Example

```bash
shm_state_set "/dev/shm/zudio.vol" "0.42"
```

##### Arguments

* **$1** (string): Destination path of the state file.
* **$2** (string): Value to write (may be an empty string).

##### Exit codes

* **0**: State written atomically.
* **1**: Missing arguments.
* **91**: Fatal write or rename failure (triggers `msg_fatal -e 91`).

##### Output on stderr

* Error diagnostic on invalid arguments, or fatal message if the write fails.

---

<a id="libsysmodulebash"></a>

## sys/.module.bash

Operating system and service lifecycle integration utilities.

### Overview

System-level integration libraries such as systemd-logind sleep/resume monitoring (`sys/power`).

---

<a id="libsyspowerbash"></a>

## lib/sys/power.bash

System suspend/resume event monitor with systemd-logind delay inhibitor.

### Overview

Monitors `org.freedesktop.login1` `PrepareForSleep` D-Bus signals via a
persistent `gdbus monitor` stream while holding a `systemd-inhibit --mode=delay`
sleep lock. Emits `POWER SUSPEND` and `POWER RESUME` lines to a multiplexed
event file descriptor and releases the delay inhibitor cleanly when the caller
acknowledges suspend completion via `power_suspend_ack`.

### Index

* [power_watch_stop](#power-watch-stop)
* [power_watch_start](#power-watch-start)
* [power_suspend_ack](#power-suspend-ack)

<a id="power-watch-stop"></a>

#### power_watch_stop

Stop the background power event watcher and remove its ACK FIFO.

##### Exit codes

* **0**: Always succeeds.

<a id="power-watch-start"></a>

#### power_watch_start

Start watching system suspend/resume events and emit `POWER SUSPEND` / `POWER RESUME` to `<out_fd>`.

##### Example

```bash
power_watch_start "$mux_wfd" "fob:power" "Turn off control surface LEDs before sleep"
```

##### Arguments

* **$1** (int): Writable file descriptor receiving `POWER SUSPEND` and `POWER RESUME` lines.
* **$2** (string): Inhibitor `--who` label (defaults to `${APP_NAME:-libsh}:power`).
* **$3** (string): Inhibitor `--why` description (defaults to `"Prepare daemon state before sleep"`).
* **$4** (int): Maximum seconds to hold the sleep delay lock awaiting `power_suspend_ack` (defaults to `10`).
* **$5** (string): Optional custom ACK FIFO path (auto-created in runtime dir if omitted).

##### Exit codes

* **0**: Watcher started (or cleanly skipped if `gdbus`/`systemd-inhibit` unavailable).
* **1**: Missing `<out_fd>` argument or FIFO creation failure.

<a id="power-suspend-ack"></a>

#### power_suspend_ack

Release the active `systemd-inhibit` sleep delay lock after completing suspend cleanup.

##### Exit codes

* **0**: Always succeeds.

---

<a id="libtextmodulebash"></a>

## text/.module.bash

Text processing, formatting, and string utilities.

### Overview

Pure-Bash and lightweight text manipulation libraries.

---

<a id="libtextformatbash"></a>

## lib/text/format.bash

Human-readable byte and text formatting helpers.

### Overview

Provides lightweight pure-Bash formatting utilities (such as `format_bytes`)
with zero external forks.

### Index

* [format_bytes](#format-bytes)

<a id="format-bytes"></a>

#### format_bytes

Format a byte count into a human-readable binary unit string (`B`, `K`, `M`, `G`, `T`, `P`).

##### Example

```bash
format_bytes 1536        # -> 1K
format_bytes 1073741824  # -> 1G
```

##### Arguments

* **$1** (int): Non-negative integer size in bytes.

##### Exit codes

* **0**: Always succeeds.

##### Output on stdout

* Formatted size string (integer value with unit suffix).

---

<a id="libvcsmodulebash"></a>

## vcs/.module.bash

Version control system helpers and ignore-filter utilities.

### Overview

Git and VCS integration libraries such as `.gitignore` stream filtering (`vcs/ignore`).

---

<a id="libvcsgitbash"></a>

## lib/vcs/git.bash

Git repository root discovery and version describe suffix formatting.

### Overview

Provides Git working-tree root resolution (`vcs_git_root`) and clean
`+<commits>-g<sha>[-dirty]` version suffix formatting (`vcs_git_describe_suffix`).

### Index

* [vcs_git_root](#vcs-git-root)
* [vcs_git_describe_suffix](#vcs-git-describe-suffix)

<a id="vcs-git-root"></a>

#### vcs_git_root

Populate `<out_var>` with the canonical top-level Git repository root containing `[dir]`.
Hardened against inherited `GIT_DIR`/`GIT_WORK_TREE`.

##### Example

```bash
vcs_git_root repo_root "$PWD"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the repository root path.
* **$2** (string): Directory inside the repository (defaults to `$PWD`).

##### Exit codes

* **0**: Repository root resolved.
* **1**: Directory is not inside a Git work tree.

<a id="vcs-git-describe-suffix"></a>

#### vcs_git_describe_suffix

Populate `<out_var>` with `+<commits>-g<sha>[-dirty]` (or `-dirty` / `+g<sha>[-dirty]`) for `<dir>`.

##### Example

```bash
vcs_git_describe_suffix suffix "$LIBSH_HOME" "v*"
```

##### Arguments

* **$1** (string): Name of caller variable (`local -n`) to receive the suffix string (empty if clean on tag or not Git).
* **$2** (string): Directory inside the Git repository.
* **$3** (string): Tag glob pattern passed to `git describe --match` (defaults to `*`).

##### Exit codes

* **0**: Always succeeds.

---

<a id="libvcsignorebash"></a>

## lib/vcs/ignore.bash

Filter file path streams using active Version Control System ignore rules.

### Overview

Filters NUL-delimited file paths on standard input against the ignore rules
(such as `.gitignore`) of a target VCS repository root, passing through
all paths unchanged when no supported VCS repository is detected.

Currently supports Git repositories (falling back to pass-through outside Git).

### Index

* [vcs_filter_ignored](#vcs-filter-ignored)

<a id="vcs-filter-ignored"></a>

#### vcs_filter_ignored

Filter NUL-delimited paths on stdin, omitting paths ignored by the VCS at `<repo_dir>`.
Accepts absolute paths under `[base_dir]` or repository-relative paths (e.g. `lib/foo.bash`
or `./lib/foo.bash`) and preserves the original input path format on stdout.

##### Example

```bash
find "$root_dir" -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT" "$root_dir"
find lib -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT"
```

##### Arguments

* **$1** (string): Path to the VCS repository root (e.g. `$LIBSH_HOME`).
* **$2** (string): Optional path prefix to strip before querying VCS ignore rules (defaults to `$1`).

##### Exit codes

* **0**: Filtering completed successfully.

##### Input on stdin

* NUL-delimited list of file paths.

##### Output on stdout

* NUL-delimited list of non-ignored file paths (preserving original formatting).
