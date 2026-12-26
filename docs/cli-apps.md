<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH CLI Applications Reference

## Contents

* [bin/check-libsh](#bincheck-libsh) — Unified test, documentation, ShellCheck, and SPDX REUSE compliance runner for LibSH.
* [bin/fob](#binfob) — Unified PreSonus FaderPort Classic V1 (ctrl/CTRL/from_ctrl) to Carla Audio Plugin Host (host/HOST/from_host) bidirectional event based bridge daemon `bin/fob`, and see also the bonus Zudio Commander (cmd/CMD/from_cmd/) CLI command script `bin/zudio`.
* [bin/gen-docs-libsh](#bingen-docs-libsh) — Generates SPDX-licensed Markdown API and CLI reference docs using `shdoc`.
* [bin/libsh-env](#binlibsh-env) — LibSH environment manager for users and developers.
* [bin/shellcheck](#binshellcheck) — LibSH-aware ShellCheck wrapper with zero-boilerplate transitive import resolution.
* [bin/zudio](#binzudio) — Zudio Commander - simple command-line audio switcher (mute, channel, device, pan, etc).

---

<a id="bincheck-libsh"></a>

## bin/check-libsh

Unified test, documentation, ShellCheck, and SPDX REUSE compliance runner for LibSH.

### Overview

Runs the LibSH verification pipeline across four stages:
1. **Unit, Integration & Interactive Tests (`test`):** Executes `tests/test_*.bash` suites (including hostile-shell and interactive PTY REPL checks in `tests/test_interactive.bash`).
2. **Documentation Freshness (`docs`):** Verifies `docs/reference.md` and `docs/cli-apps.md` match `shdoc` output via `bin/gen-docs-libsh check`.
3. **Static Analysis (`lint`):** Lints shell scripts via `bin/shellcheck` with automatic `libsh source` import resolution.
4. **SPDX License Compliance (`reuse`):** Validates copyright and license headers via `reuse lint`.

> **Note:** Fails fast if LIBSH_DIRTY=1 (set by `libsh-env <unload|none>`).

<a id="staged-index-mode---staged"></a>

#### Staged Index Mode (`--staged`)

Designed for Git `pre-commit` hooks (`bin/check-libsh --staged --strict`), `--staged`
exports the exact Git staging index into an ephemeral directory via `git checkout-index -a`
(cleaned up automatically on `EXIT`, `INT`, and `TERM` via `core/trap`):
* **Excludes untracked files & unstaged hunks:** Scratch files (e.g., `TODO`) and uncommitted working-tree edits cannot cause false positives or mask missing changes.
* **Tests & docs run against staged state:** `run_tests` and `check_docs` verify the exact tree about to be committed.
* **Scoped ShellCheck & REUSE checks:** `run_shellcheck` lints only staged scripts (resolving `lib/` imports from the staged tree), and `check_reuse` runs `reuse lint-file` on staged files—catching missing SPDX headers as well as unstaged `.license` sidecars or `REUSE.toml` rules.

---

<a id="binfob"></a>

## bin/fob

Unified PreSonus FaderPort Classic V1 (ctrl/CTRL/from_ctrl) to Carla Audio Plugin Host (host/HOST/from_host) bidirectional event based bridge daemon `bin/fob`, and see also the bonus Zudio Commander (cmd/CMD/from_cmd/) CLI command script `bin/zudio`.

### Overview

Connects a PreSonus FaderPort Classic V1 MIDI controller surface to a Linux
Carla audio effects host (plugin 'rack'), bridging hardware fader, rotary knob
and buttons with Carla host OSC callbacks and plugin parameters.

Depends on **LibSH** along with external CLI utilities: `aseqdump`, `oscdump`,
`pw-link`, `python3` (`libasound.so.2`), and `stdbuf`.

<a id="usage"></a>

#### Usage

```text
fob [ help | version ]
```

`fob` takes no runtime options other than `help` or `version`.

> **Hardware Note (FaderPort Classic V1):** On cold USB power-up, the unit boots in HUI mode (`Write` LED lit). `fob` automatically links PipeWire's `Midi-Bridge` keepalive port and sends the Native Mode SysEx handshake (`91 00 64` + `F0 00 01 06 02 01 01 F7`) on connect—no manual button presses are needed. *(If the unit was manually switched into Ableton LIVE/MCU mode via `Stop` + `Output`, hold **Stop (`[]`)** for ~2 seconds and press **Undo** to return to default mode so `fob` can re-initialize Native Mode.)*

<a id="audio-event-handling-matrix"></a>

#### Audio Event Handling Matrix

| Link | Direction | Transport | Health / Reconnect Rule |
| :--- | :--- | :--- | :--- |
| `fob > host` | Outbound | Persistent ALSA seq (`libasound`) + `pw-link` | Checked on `TICK`; re-syncs all 5 states when Carla starts. |
| `fob < host` | Inbound | `oscdump` TCP listener -> OSC stream | Stays open permanently; re-sends `/register` on Carla `0->1`. |
| `fob > ctrl` | Outbound | Persistent ALSA seq (`libasound`) | Kept alive by `_ctrl_keepalive_usb_out`; inits on CTRL connect. |
| `fob < ctrl` | Inbound | `aseqdump -p "$CTRL_PORT"` -> CTRL stream | Self-healing subshell emits `CTRL CONNECTED` / `DISCONNECTED`. |
| `zudio > fob` | Inbound | Named FIFO (`$FOB_CMD_FIFO`) -> `CMD` stream | Non-blocking command queue for zero-latency CLI control. |

<a id="event-producers--outbound-worker-zero-polling-multiplexed-stream"></a>

#### Event Producers & Outbound Worker (Zero-Polling Multiplexed Stream)

Instead of polling file descriptors with `read -t`, four blocking kernel-scheduled
background producers write tagged lines (`CTRL ...`, `HOST ...`, `CMD ...`, `TICK ...`)
into a single anonymous FIFO pipe (`$mux_fd`), while a persistent `python3`
outbound worker handles all ALSA MIDI and OSC socket writes with zero `fork()` overhead:

* **Producer 1 (`_start_host_feeder`):** Event-driven Carla host event OSC stream listener (`stdbuf -o0 oscdump`). Blocks in the kernel until an OSC packet arrives on `LISTENER_PORT` emitting `HOST <line>`.
* **Producer 2 (`_start_ctrl_feeder`):** Event-driven FaderPort controller ctrl event MIDI stream listener (`stdbuf -oL aseqdump`) with automatic USB hotplug recovery. Blocks in the kernel until a MIDI event arrives or the USB device disconnects, emitting `CTRL CONNECTED`, `CTRL <event>`, or `CTRL DISCONNECTED`.
* **Producer 3 (`_start_tick_feeder`):** Low-frequency health timer TICK event generator (`sleep "$CARLA_HEALTH_INTERVAL"`) emitting `TICK check` to trigger Carla port/link health verification.
* **Producer 4 (`_start_cmd_feeder`):** Event-driven local cli/command event stream listener on `$FOB_CMD_FIFO` (`zudio` -> `fob`), blocking in the kernel until a command arrives and emitting `CMD <line>`.
* **Outbound Worker (`_start_out_worker`):** Persistent outbound events process (`python3` `ctypes` `libasound.so.2`) for ALSA sequencer MIDI events output and native sockets for Carla host OSC `/register` & `/unregister` events output, eliminating per-event process-spawn jitter (~2–15 ms -> ~0.15 ms).

<a id="architecture--power-efficiency-notes"></a>

#### Architecture & Power Efficiency Notes

* **Zero Polling & Ultra-Low CPU Usage:** The main loop executes `read -r tag payload <&"$mux_fd"`, sleeping inside the Linux kernel until a producer flushes a line. Because there is no busy-wait or `read -t` polling loop, `fob` consumes near-zero idle CPU and allows the CPU to enter deep power-saving C-states while delivering instant fader response.
* **Single-Process State Consistency:** All state variables (`fader_touched`, `_CACHED_VOL`, `ctrl_connected`, `carla_connected`, `_LED_STATE`) live inside the main shell process, eliminating cross-process race conditions while syncing atomic tmpfs state files via LibSH.
* **PipeWire USB-MIDI Keepalive:** `_ctrl_keepalive_usb_out` links `Midi-Bridge:Midi Through Port-1 (capture)` to the FaderPort playback port via `pw-link`, keeping PipeWire's USB-MIDI OUT stream awake so FaderPort LEDs and the motorized fader continue working even when Carla is closed.

---

<a id="bingen-docs-libsh"></a>

## bin/gen-docs-libsh

Generates SPDX-licensed Markdown API and CLI reference docs using `shdoc`.

### Overview

Scans `libsh.bash`, all `.bash`/`.sh` libraries under `lib/`, and executable scripts
in `bin/` to build `docs/reference.md` and `docs/cli-apps.md` with a top-level
title and hierarchical Table of Contents.

When `--staged` is passed, exports the Git index to an ephemeral directory via
`git checkout-index -a` so generated docs reflect only staged changes, ignoring
unstaged working-tree edits and untracked files.

---

<a id="binlibsh-env"></a>

## bin/libsh-env

LibSH environment manager for users and developers.

### Overview

Manages loading, switching, inspecting, and unloading LibSH across interactive
shells/new terminal tabs (`Ctrl+Shift+T`) without editing `~/.bashrc` each
time you change the LibSH mode.

Supports automatic Git-checkout detection (`auto`/`dev`), standard installation
prefixes (`local`, `opt`, `usr`), directory-aware mode detection (`dir`),
custom paths (`.`, `../my/libsh`), dirty-shell tracking (`LIBSH_DIRTY`), in-place
self-upgrading (of `libsh-env()`) when switching to a newer LibSH tree, and safe
subprocess inspection via `libsh-env env`.

### Operation

1. **Shell Integration (`~/.bashrc`):**
To enable LibSH environment management, in `~/.bashrc` source `etc/libsh.bashrc`
from your install prefix or repo checkout (it automatically locates its paired
`bin/libsh-env`):

```bash
. ~/.local/share/libsh/etc/libsh.bashrc   # Installed to ~/.local, just load it thanks
. ~/dev/libsh/etc/libsh.bashrc            # Repo at ~/dev/libsh, just load it thanks
```

```bash
## Alternatively, customize ~/.bashrc pre-loading of LibSH in your shells:
#libsh_env_post_load() { export LIBSH_PATH="HOME/dev/my-libs:LIBSH_PATH"; }
#libsh_env_post_unload() { ...; }   # post unload hook - clean up custom env
if [[ -r "$HOME/.local/bin/libsh-env" ]]; then
. "$HOME/.local/bin/libsh-env"   # load LibSH environment manager
libsh-env init -q "$@"           # load current LibSH mode
fi
## Do not use libsh_env_pre_load unless you know libsh_env_post_load does not suffice:
#libsh_env_pre_load() { export LIBSH_PATH="$HOME/dev/my/my-bash-libs:$2/lib"; }

## Open a fresh, completely clean sub-shell with no preloaded LibSH (without altering saved state):
alias cleanshell='env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
## Replace the current shell process with a clean shell:
alias cleanshell-replace='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
```

(When sourced, `bin/libsh-env` defines the `libsh-env` shell function in the
current shell environment and registers interactive tab-completion for
`libsh-env`.)

2. **Tab Inheritance (`Ctrl+Shift+T`):**
`libsh-env` exports `LIBSH_MODE` into the active shell's environment. When you
open a new shell/terminal or window from that shell, the terminal emulator passes
both `$PWD` and exported environment variables (`LIBSH_MODE`) to the new shell:
- After `libsh-env none`: `LIBSH_MODE=none` is exported, so every `Ctrl+Shift+T`
tab starts completely clean with zero LibSH variables, functions, or dirty state.
- After `libsh-env load dev` (or `auto` inside a repo): new tabs opened in the
repo root or any subdirectory resolve `git rev-parse --show-toplevel` and load
that checkout automatically.
- After `libsh-env load local`: new tabs force `~/.local/share/libsh` even when
opened inside a development repository.
- After `libsh-env load dir`: walks up from `$PWD` to find a LibSH root;
if it matches a standard mode (`dev`, `local`, `opt`, `usr`), sets `LIBSH_MODE`
to that mode, otherwise sets `LIBSH_MODE=dir`.
- After `libsh-env load <dir>` (including `.` or a prefix like `/opt`): resolves
`<dir>` (checking `<dir>/share/libsh`, `<dir>/libsh`, or walking up to a LibSH
root) to an absolute physical path and exports it as `LIBSH_MODE`, so new tabs
load that exact directory regardless of their starting `$PWD`.

3. **In-Place Switching & `LIBSH_DIRTY` Safety:**
Because Bash cannot automatically track and unset arbitrary functions, aliases,
or `readonly` globals defined by previously sourced user libraries, unloading or
hot-swapping an active LibSH session in the same shell marks `LIBSH_DIRTY=1`
and prints a warning. Project-local tools (`bin/check-libsh`,
`bin/gen-docs-libsh`), and if needed then additional tooling in e.g.
`pre-commit` hooks, can check `[[ "${LIBSH_DIRTY:-0}" == "1" ]]` and abort
with a clear prompt to open a fresh shell/terminal for a
guaranteed clean test run.

4. **Subprocess vs. Sourced Execution:**
- Executing `libsh-env env` as a standalone binary prints the exported LibSH
environment variables (`LIBSH_VERSION`, `LIBSH_DIRTY`, `LIBSH_HOME`, `LIBSH_PATH`).
- Executing state-changing commands (`load`, `unload`, `none`) as a subprocess
prints setup instructions explaining how to source `bin/libsh-env` in `~/.bashrc`.

5. **Lifecycle Hooks (`libsh_env_post_load()` / `libsh_env_post_unload()` / `libsh_env_pre_load()`):**
Users can define optional shell functions in `~/.bashrc` (or any time
before calling `libsh-env load` or `unload`) to customize `LIBSH_PATH` or clean up
site state across initial mode loads, mode switches, and unloads:
- `libsh_env_post_load() "$LIBSH_MODE" "$LIBSH_HOME"`: Invoked after `libsh.bash`
loads successfully (skipped for `none`). Ideal for mode-conditional
`LIBSH_PATH` prepends/appends or site library preloading.
- `libsh_env_post_unload() "$PREV_MODE"`: Invoked immediately after
`unload` and before switching modes, whenever an active LibSH session
was previously loaded.
- `libsh_env_pre_load() "$LIBSH_MODE" "$LIBSH_HOME"`: Invoked when LibSH is about
to load (skipped for `none`). WARNING: Normally not needed, use
`libsh_env_post_load()` to customize LIBSH_PATH!

### Index

* [libsh-env](#libsh-env)

<a id="libsh-env"></a>

#### libsh-env

Interactive LibSH environment loader, switcher, and inspector.

##### Example

```bash
libsh-env load
libsh-env load --quiet auto
libsh-env [load] local                # Use ~/.local/share/libsh
libsh-env load dev
libsh-env load dir                    # dynamic walk up from $PWD, determine mode
libsh-env load .                      # pin LibSH tree containing $PWD (canonical path)
libsh-env load ~/test/libsh-scratch
libsh-env ~/test/libsh-scratch
libsh-env unload
libsh-env upgrade
libsh-env reload --force dev
libsh-env status
libsh-env env
```

##### Arguments

* **$1** (string): Subcommand: `init`, `load`, `upgrade` (`reload`), `unload` (`none`), `status`, `env`, `version`, or `help`.
* **$2** (string): Optional `-f` | `--force` (for `upgrade`/`reload`) or `-q` | `--quiet` flag, or mode/target (`auto`, `dev`, `local`, `opt`, `usr`, `dir`, or `<dir>`). Note: `load` may be omitted.
* **$3** (string): Optional mode when `$2` is `-q` | `--quiet`.

##### Exit codes

* **0**: Subcommand succeeded.
* **1**: Unknown subcommand or requested `libsh.bash` target could not be found.

##### Output on stdout

* Formatted status output for `status`, variable list for `env`, or version for `version`.

##### Output on stderr

* Warnings when hot-swapping/unloading (`LIBSH_DIRTY=1`) or missing target paths.

---

<a id="binshellcheck"></a>

## bin/shellcheck

LibSH-aware ShellCheck wrapper with zero-boilerplate transitive import resolution.

### Overview

Wraps the system `shellcheck` binary so developers, editors (VS Code, Neovim,
Emacs, JetBrains), and CI runners can lint LibSH scripts without sprinkling
`# shellcheck source=...` comments across source files.

On each run, builds a single unified shadow directory mirroring `LIBSH_PATH`
(preserving colon-separated search precedence and `.bash` -> `.sh` fallback
semantics) alongside target files, rewriting `libsh|, source|.` lines into
native `. "..."` statements on the exact same line number.

---

<a id="binzudio"></a>

## bin/zudio

Zudio Commander - simple command-line audio switcher (mute, channel, device, pan, etc).

### Overview

A lightweight CLI audio switcher designed for quick terminal control or custom
GNOME menu shortcuts. Depends on **LibSH**.

When the `fob` bridge daemon is running, `zudio` dispatches commands directly
to `fob`'s event FIFO (`$FOB_CMD_FIFO`) in under 0.1 ms with zero subprocess
forks. If `fob` is not running, `zudio` falls back to executing the `audio/audio`
and `audio/faderport` library calls directly.

See `_zudio_usage()` in `bin/zudio` (or run `zudio --help`) for full usage details.

<a id="usage"></a>

#### Usage

```text
zudio {target} {command}
```

<a id="targets--commands"></a>

#### Targets & Commands

* `sink { USB_DAC | DELL_Speakerphone | Built-in_audio | NuraPhones }` — Switch active hardware audio sink.
* `pan { 0..127 | hard-right | hard-left | center | right | left }` — Set stereo pan position.
* `mute { on | off | toggle }` — Control audio mute state.
* `channel { 0..4 | toggle }` — Select A/B Tester channel (`0` mutes A/B Tester; `toggle` switches between `DEFAULT_CHANNEL1` and `DEFAULT_CHANNEL2`).
* `compressor1 { on | off | toggle }` — Toggle `compressor1` state.
