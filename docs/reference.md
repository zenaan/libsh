<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# libsh.bash

Fast zero-fork GNU Bash 4.3+ module/dependency loader, tracker, and installer.

## Overview

Core LibSH module loader, dependency manager, and prefix installer.
Provides hierarchical library and module-directory importing (`libsh source`,
`libsh source -r|--recurse`), relative sibling loading (`libsh source --rel`,
`libsh locate --rel`), zero-boilerplate include guards (`libsh guard`),
circular dependency detection, dependency graph inspection (`libsh list {sourced|tree}`),
live module reloading (`libsh reload [--all]`), and manifest-tracked prefix
installation (`libsh install`, `libsh uninstall`).
Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
`source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).

## Index

* [libsh](#libsh)

### libsh

Core LibSH module loader, dependency manager, and installer dispatcher.
Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
`source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).

Subcommand highlights:
- `source` (`.`): Load libraries (`.bash` -> `.sh` fallback) or module directories
(flat by default, recursive with `-r|--recurse`, caller-relative with `--rel`).
- `locate`: Resolve an asset or module path across `LIBSH_PATH` (or `--rel` to caller).
- `guard`: Zero-fork include guard (`libsh guard && return 0`).
- `reload`: Evict cache/guard and hot-reload `<lib>` or `--all` (sets `LIBSH_DIRTY=1`).
- `list` (`ls`): Print loaded files in load order (`.`|`sourced`) or dependency edges (`tree`).
- `install` / `uninstall`: Install or remove components (`all`, `core`, `zudio`, `fob`)
under `--prefix` (default `~/.local`) and `--destdir`, tracking `# version:` and
`# components:` in `.libsh-manifest` and requiring `-f|--force` on downgrades.
- `env` / `status`: Print `LIBSH_*` environment variables or runtime summary.

#### Example

```bash
. /path/to/libsh.bash
, . core/msg core/trap shm/state
, . -r audio
worker_py="$(libsh locate audio/fob-out.py)"
, reload core/msg
, list .
, list tree
, status
, env
, install --prefix ~/.local core
, install -f --prefix ~/.local all
```

#### Arguments

* **$1** (string): Subcommand: `source` (`.`), `locate`, `guard`, `reload`, `list` (`ls`), `install`, `uninstall`, `env`, `status`, `help`, or `version` (`--version`, `-V`).
* **...** (any): Subcommand flags (`-r|--recurse`, `--rel`, `--all`, `--prefix`, `--destdir`, `-f|--force`, `-n|--dry-run`, `-q|--quiet`, `--help`, `--version`) and target arguments.

#### Output on stdout

* Canonical file path for `locate`, version string for `version`, dependency output for `list`, runtime summary for `status`, `KEY=VALUE` pairs for `env`, or install/uninstall summary.

#### Output on stderr

* Usage hints, missing-module diagnostics, downgrade refusal errors, `libsh-env` redirect warnings, or circular dependency chains on error.


---

# lib/audio/audio.bash

Carla MIDI control, PipeWire sink routing, and shared tmpfs audio state.

## Overview

Provides zero-subshell hardware device lookup (`dev2idx`), PipeWire/qpwgraph
sink routing (`select_hw_sink`), and atomic tmpfs-backed state getters/setters
for volume, stereo pan, mute, compressor1, and LSP A/B Tester channel selection.

Supports injectable outbound transport hooks (`AUDIO_MIDI_SEND_FN` and
`AUDIO_OSC_SEND_FN`) so long-lived daemons like `fob` can dispatch MIDI/OSC
through a persistent worker without per-event process forks.

---

# lib/audio/ctrl/faderport.bash

Multi-instance PreSonus FaderPort Classic V1 hardware driver.

## Overview

Pure hardware abstraction layer for one or more PreSonus FaderPort Classic V1
control surfaces (`dev_id` = `fp1`, `fp2`, ...). Translates raw `aseqdump`
MIDI streams into normalized semantic control events (`fader`, `fader_touch`,
`pan_encoder`, `btn_*`) and renders LED / 10-bit motorized fader feedback.

Contains zero host (Carla/PipeWire) coupling and zero state persistence policy.

---

# lib/audio/faderport.bash

PreSonus FaderPort Classic V1 hardware control, LEDs, motor fader, and PipeWire USB-MIDI keepalive.

## Overview

Provides note/control lookup tables (`ctrl_notes`, `ctrl_note_toggles`), 10-bit
motor fader byte conversion (`_ctrl_vol_to_hex`), cached LED updates (`set_led`),
Native Mode initialization (`ctrl_init`), full 5-parameter state synchronization
(`ctrl_init_states`), and PipeWire USB-MIDI OUT keepalive (`_ctrl_keepalive_usb_out`).

---

# lib/core/msg.bash

Stream-aware, theme-adaptive structured diagnostic logging for LibSH.

## Overview

Provides zero-subshell diagnostic logging (`msg_info`, `msg_warn`, `msg_error`,
`msg_debug`, `msg_cmd`), usage formatting (`msg_usage`), plain output (`msg_text`),
and clean fatal termination (`msg_fatal`). Automatically resolves dark/light
ANSI themes via `MSG_THEME` or `COLORFGBG` and respects `NO_COLOR` and `FORCE_COLOR`.

## Index

* [msg_fatal](#msg_fatal)
* [msg_error](#msg_error)
* [msg_warn](#msg_warn)
* [msg_info](#msg_info)
* [msg_debug](#msg_debug)
* [msg_cmd](#msg_cmd)
* [msg_usage](#msg_usage)
* [msg_text](#msg_text)

### msg_fatal

Print a fatal error message to stderr and terminate the process.

#### Example

```bash
msg_fatal "Config file missing:" "/etc/app.conf"
msg_fatal -e 91 "Write failed:" "$target_file"
```

#### Arguments

* **$1** (string): Optional `-e <0-255>` exit code flag, or the primary message prefix.
* **$2** (string): Highlighted message token (or exit code if `$1` is `-e`).
* **...** (string): Additional trailing message tokens.

#### Exit codes

* **1**: Default exit status when `-e` is omitted or invalid.
* 0-**255**: Custom exit status when specified via `-e <code>`.

#### Output on stderr

* Formatted `FATAL:` diagnostic line.

### msg_error

Print a recoverable error message to stderr without exiting.

#### Example

```bash
msg_error "Invalid port:" "$port"
```

#### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

#### Exit codes

* **0**: Always succeeds.

#### Output on stderr

* Formatted `ERROR:` diagnostic line.

### msg_warn

Print a warning message to stderr.

#### Example

```bash
msg_warn "Using fallback directory:" "/tmp"
```

#### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

#### Exit codes

* **0**: Always succeeds.

#### Output on stderr

* Formatted `WARN:` diagnostic line.

### msg_info

Print an informational message to stderr.

#### Example

```bash
msg_info "Starting service" "v1.0"
```

#### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

#### Exit codes

* **0**: Always succeeds.

#### Output on stderr

* Formatted `INFO:` diagnostic line.

### msg_debug

Print a debug message to stderr when `DEBUG=1` is set.

#### Example

```bash
DEBUG=1 msg_debug "Resolved path:" "$target"
```

#### Arguments

* **$1** (string): Primary message prefix.
* **$2** (string): Optional highlighted message token.
* **...** (string): Additional trailing message tokens.

#### Exit codes

* **0**: Always succeeds.

#### Output on stderr

* Formatted `DEBUG:` diagnostic line when `DEBUG=1`.

### msg_cmd

Print a command execution trace line to stderr.

#### Example

```bash
msg_cmd "ffmpeg" -i input.wav output.flac
```

#### Arguments

* **$1** (string): Command or binary name (highlighted).
* **...** (string): Command arguments.

#### Exit codes

* **0**: Always succeeds.

#### Output on stderr

* Formatted `CMD:` trace line.

### msg_usage

Print a formatted command usage line to stdout.

#### Example

```bash
msg_usage "Usage:" "$APP_NAME" "{start|stop}"
```

#### Arguments

* **$1** (string): Leading label (e.g., `Usage:`).
* **$2** (string): Highlighted program or command name.
* **...** (string): Syntax specification tokens.

#### Exit codes

* **0**: Always succeeds.

#### Output on stdout

* Formatted usage string (colored when stdout is a TTY).

### msg_text

Print plain text to stdout without ANSI prefixes.

#### Example

```bash
msg_text "Operation completed."
```

#### Arguments

* **...** (string): Text tokens joined by spaces (or one line per argument if using `"$@"`).

#### Exit codes

* **0**: Always succeeds.

#### Output on stdout

* Plain text line.

---

# lib/core/trap.bash

Composable LIFO EXIT cleanup stack with INT/TERM signal forwarding.

## Overview

Allows multiple modules and scripts to register teardown functions safely
without overwriting earlier `trap ... EXIT` handlers. Executes callbacks
in reverse registration (LIFO) order, preserves the script's original exit
code, and forwards `INT` (130) and `TERM` (143) signals through the stack.

## Index

* [trap_on_exit](#trap_on_exit)

### trap_on_exit

Register a cleanup function to execute on script exit in LIFO order.

#### Example

```bash
cleanup_tmp() { rm -rf -- "$TMP_DIR"; }
trap_on_exit cleanup_tmp
```

#### Arguments

* **$1** (string): Name of an existing shell function to invoke during teardown.

#### Exit codes

* **0**: Callback registered successfully.
* **1**: Missing or empty function name argument.

#### Output on stderr

* Error diagnostic if `$1` is empty or invalid.

---

# lib/core/yaml.bash

Layered YAML-to-Bash compiler and mtime-cached config loader.

## Overview

Compiles one or more YAML files (merged left-to-right; later definitions
override earlier ones) via `lib/core/yaml-compile.py` into sourceable GNU
Bash associative arrays (`CFG_FLAT`, `CFG_SETTINGS`, etc.).

## Index

* [yaml_lint](#yaml_lint)
* [yaml_compile](#yaml_compile)
* [yaml_load](#yaml_load)

### yaml_lint

Validate syntax and schema rules across one or more layered YAML files.

#### Arguments

* **...** (string): One or more YAML file paths (merged left-to-right).

#### Exit codes

* **0**: Valid YAML and schema.
* **1**: Parse or schema validation error.

### yaml_compile

Compile layered YAML files into an atomic sourceable Bash file.

#### Arguments

* **$1** (string): Destination `.bash` file path.
* **...** (string): One or more YAML file paths (merged left-to-right).

### yaml_load

Load layered YAML configs via an mtime-cached compiled Bash file.
Recompiles only when any source YAML or the compiler script is newer than `$cache_file`.

#### Arguments

* **$1** (string): Cache `.bash` path (e.g., `$STATE_DIR/config.compiled.bash`).
* **...** (string): One or more YAML file paths (merged left-to-right).

---

# lib/shm/state.bash

Atomic file-backed state persistence (designed for `/dev/shm` or tmpfs).

## Overview

Provides lightweight key-free state file helpers (`shm_state_get` and `shm_state_set`)
using temporary file creation and atomic rename so concurrent readers never
observe half-written state files.

## Index

* [shm_state_get](#shm_state_get)
* [shm_state_set](#shm_state_set)

### shm_state_get

Read a state file into a caller nameref variable, initializing with a default if missing or empty.

#### Example

```bash
shm_state_get current_vol "/dev/shm/zudio.vol" "0.75"
```

#### Arguments

* **$1** (string): Name of the caller variable to populate
* **$2** (string): Path to the state file.
* **$3** (string): Default value written and returned if the file does not exist or is empty.

#### Exit codes

* **0**: State value retrieved or initialized successfully.
* **1**: Invalid arguments or nameref collision.

#### Output on stderr

* Error diagnostic on invalid argument count or colliding nameref name.

### shm_state_set

Atomically write a value to a state file via temp-file rename.

#### Example

```bash
shm_state_set "/dev/shm/zudio.vol" "0.42"
```

#### Arguments

* **$1** (string): Destination path of the state file.
* **$2** (string): Value to write (may be an empty string).

#### Exit codes

* **0**: State written atomically.
* **1**: Missing arguments.
* **91**: Fatal write or rename failure (triggers `msg_fatal -e 91`).

#### Output on stderr

* Error diagnostic on invalid arguments, or fatal message if the write fails.

---

# lib/vcs/ignore.bash

Filter file path streams using active Version Control System ignore rules.

## Overview

Filters NUL-delimited file paths on standard input against the ignore rules
(such as `.gitignore`) of a target VCS repository root, passing through
all paths unchanged when no supported VCS repository is detected.

Currently supports Git repositories (falling back to pass-through outside Git).

## Index

* [vcs_filter_ignored](#vcs_filter_ignored)

### vcs_filter_ignored

Filter NUL-delimited paths on stdin, omitting paths ignored by the VCS at `<repo_dir>`.
Accepts absolute paths under `[base_dir]` or repository-relative paths (e.g. `lib/foo.bash`
or `./lib/foo.bash`) and preserves the original input path format on stdout.

#### Example

```bash
find "$root_dir" -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT" "$root_dir"
find lib -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT"
```

#### Arguments

* **$1** (string): Path to the VCS repository root (e.g. `$LIBSH_HOME`).
* **$2** (string): Optional path prefix to strip before querying VCS ignore rules (defaults to `$1`).

#### Exit codes

* **0**: Filtering completed successfully.

#### Input on stdin

* NUL-delimited list of file paths.

#### Output on stdout

* NUL-delimited list of non-ignored file paths (preserving original formatting).
