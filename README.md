<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH — The GNU Bash Library Loader
[![CI](https://github.com/zenaan/libsh/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zenaan/libsh/actions/workflows/ci.yml)
[![REUSE status](https://api.reuse.software/badge/github.com/zenaan/libsh)](https://api.reuse.software/info/github.com/zenaan/libsh)
[![License: GPL-3.0 / LGPL-3.0 / MIT](https://img.shields.io/badge/License-GPL--3.0%20%7C%20LGPL--3.0%20%7C%20MIT-blue.svg)](#license)
[![Bash 4.3+](https://img.shields.io/badge/%23!%2Fusr%2Fbin%2Fenv%20bash-4.3%2B-1f425f.svg?logo=gnubash&logoColor=white)](https://www.gnu.org/software/bash/)
[![ShellCheck](https://img.shields.io/badge/ShellCheck-passing-brightgreen.svg?logo=gnubash&logoColor=white)](https://www.shellcheck.net/)


**LibSH** zero-fork module/dependency loader and tracker.

LibSH for GNU Bash4.3+: load+track shell modules & load assets in LIBSH_PATH (hierarchical, deterministic, symlink aware, circular-dependency guarding); fast 0-fork, 0-deps, cozy+lean, peformance first; end to end test suite.

Motivated by yearnings (and prior years test implementations) of and for Bash module support, and the immediate itch scratching of a yt-dlp wrapper and connecting a PreSonus FaderPort Classic V1 midi control surface device to a Linux Carla effects host rack.

* **Zero-dependency, strict-mode core:** `libsh.bash` requires no external binaries and runs cleanly under fail-fast strict mode (`set -euo pipefail`) by default.
* **Cozy ergonomics & git-style routing:** Source `libsh.bash` and import modules via `libsh` dispatcher or the zero-friction cozy `,` shorthand (with sub-command `source` or `.` idiom), e.g., `, . core/msg media/video/recode`) - no global namespace pollution.
* **Lean & performance-first:** Only actively used modules are included to avoid bloat, and new modules are accepted only when they are robust and fast—elegance is welcome where performance is never sacrificed.
* **Near-zero subshell overhead:** Startup uses at most **one subshell** to resolve `LIBSH_HOME` (or **zero subshells** if `LIBSH_HOME` is already pre-set), while include guards (`libsh guard && return 0`) and cached imports execute purely in-process.
* **Multi-key zero-fork caching (`_LIBSH_REQ_TARGET` & `_LIBSH_LOADED`):** The first `libsh source` caches the request key, canonical path, and logical stem so every subsequent import anywhere in the dependency graph resolves immediately with **zero subshells, zero loops, and zero disk stats**.
* **Pure-Bash canonicalization & symlink deduplication:** Resolves symlinks across directory and file components via built-in `cd -P --` only when symlinks or `.`/`..` segments are present—avoiding external `realpath` forks while ensuring two symlinked paths to the same physical file are never parsed twice.
* **Deterministic `LIBSH_PATH` overrides:** Searches colon-separated directories in `LIBSH_PATH` (defaulting to `$LIBSH_HOME/lib`) strictly left-to-right like `PYTHONPATH`, letting project-local overrides take priority over shared system libraries.
* **Nested hierarchies & safe path handling:** Supports arbitrary folder trees (`core/`, `media/audio/`) alongside caller-relative imports (`libsh source --rel`), passing `--` to every `cd` and path operation so filenames starting with `-` are handled safely.
* **Zero-subshell circular dependency detection:** Tracks in-flight imports via an active load stack (`_LIBSH_LOADING` & `_LIBSH_LOAD_STACK`) separate from completed loads, aborting immediately with the exact import chain (e.g., `alpha.bash -> beta.bash -> alpha.bash`) and cleaning up stack state on failure.
* **Dependency introspection & live hot-reloading:** Inspect exact chronological load order (`libsh list loaded`), view parent-to-child import trees (`libsh list tree`), or reload modified modules live during development (`libsh reload`).
* **Isolated end-to-end test suite:** Automated tests verify syntax integrity and catch environment or variable leakage immediately.
* **POSIX .sh support:** Defaults to .bash module load, falls back to .sh, guidance on POSIX module writing (see below).
* **GPLv3 / LGPLv3 / MIT triple licensed:** Our intention is clear, our conscience knows good from evil, and we choose to do good, and not evil.
* **Full SPDX/REUSE compliance and CI:** LibSH is maintained with GitHub's CI tooling and license and resusability checking - see [docs/ci-and-contributing.md](docs/ci-and-contributing.md) for contributing details.

### Core Foundations (The Three Pillars)

LibSH keeps its core deliberately minimal, providing the three essential primitives every non-trivial Bash script needs:

1. **Module Loader (`libsh.bash`):** Fast, zero-fork-on-hit library resolution (`libsh source`), relative helper imports (`libsh source --rel`), include guards (`libsh guard`), and interactive reloading (`libsh reload`).
2. **Structured Messaging (`core/msg`):** Stream-aware, theme-adaptive (`dark`/`light` + `NO_COLOR`/`FORCE_COLOR`) diagnostic logging (`msg_info`, `msg_warn`, `msg_error`, `msg_debug`, `msg_cmd`) and clean termination (`msg_fatal -e <code>`).
3. **Composable Cleanup (`core/trap`):** A LIFO `EXIT` cleanup stack (`trap_on_exit`) with automatic `INT`/`TERM` signal forwarding so multiple modules can register teardown handlers without overwriting one another.

---

## Bundled CLI Tools

For LibSH development purposes, in addition to the core `libsh.bash` library this repository includes four standalone utilities in `bin/` (library modules so far are motivated by actual usage):

| Script | Description |
| :--- | :--- |
| [`bin/zudio`](bin/zudio) | Simple audio switcher (hardware device, A/B x4 channel chooser, mute toggle, volume, pan, compressor. |
| [`bin/fob`](bin/fob) | Connect a PreSonus FaderPort Classic V1 midi device, to a Carla effects host rack on Linux.  |
| [`bin/ytdlpz`](bin/ytdlpz) | A yt-dlp wrapper. |

`zudio` and `ytdlpz` have `--help | -h | help` for usage details, or see [docs/cli-apps.md](docs/cli-apps.md) for full examples.

---

## LibSH Quick Start & Usage

> **Terminology:** In LibSH, a **library** is a single `.bash` or `.sh` file (e.g., `core/msg`), whereas a **module** is a directory of libraries (e.g., `core`, `audio`).

---

### 0. Simple 'quick hack' usage:

```bash
#!/usr/bin/env bash

. ~/libsh/libsh.bash
, . core/msg

readonly APP_NAME="${0##*/}"

target="not sure"

msg_info "Starting" "$APP_NAME" "on target: $target"
msg_text "Ooh, it's about to get interesting.."
```

---

### 1. Environment Variables (Optional)
The LibSH .../libsh.bash library script, when sourced/loaded, automatically detects `LIBSH_HOME` (the directory containing libsh.bash) and initializes `LIBSH_PATH="$LIBSH_HOME/lib"`, so zero configuration is required for standard installs. Either variable can be overridden:

```bash
export LIBSH_HOME="/usr/local/share/libsh"    # site-wide install
export LIBSH_HOME="/opt/libsh"                # self-contained bundle install
export LIBSH_HOME="$HOME/.local/share/libsh"  # self-contained bundle user install
export LIBSH_HOME="$HOME/dev/l/libsh"         # active development checkout

# Optional: colon-separated search paths (defaults to "$LIBSH_HOME/lib")
export LIBSH_PATH="$LIBSH_HOME/lib:$HOME/.local/share/extra-libs"
```

> **Note:** `LIBSH_PATH` should point to library module directories (such as `$LIBSH_HOME/lib`), and NOT to the top-level `$LIBSH_HOME` root directory itself.

---

### 2. Sourcing LibSH in Application Scripts
In a local script (e.g., `bin/do-cool-stuff`), source `libsh.bash` directly or use the standard 4-line fallback chain for publicly distributed and root/`udev` scripts:

```bash
#!/usr/bin/env bash
set -euo pipefail

# Standard fallback chain for distributed apps and root/udev scripts
# shellcheck source=/dev/null
. "${LIBSH_HOME:-${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}/libsh}/libsh.bash" 2>/dev/null \
  || . "/usr/local/share/libsh/libsh.bash" 2>/dev/null \
  || . "/opt/libsh/libsh.bash" 2>/dev/null \
  || . "/usr/share/libsh/libsh.bash" \
  || exit 1

# Import modules using either cozy shorthand idiom or canonical forms:
, . core/msg               # idiomatic
libsh source media/audio   # canonical

# --- Main script logic ---
msg_info "Starting cool encoder" "v1.0"
```

#### Path Priority Order

| Priority | Path | Managed By | Purpose |
| :--- | :--- | :--- | :--- |
| **1 (Highest)** | `$LIBSH_HOME` | User / Project | Active development, testing, and per-project overrides |
| **2** | `${XDG_DATA_HOME:-$HOME/.local/share}/libsh` | User | User-installed personal libraries |
| **3** | `/usr/local/share/libsh/` | Local Admin | Site-wide manual installs and local overrides |
| **4** | `/opt/libsh/` | Third-Party / Admin | Self-contained bundle or root/`udev` scripts |
| **5** | `/usr/share/libsh/` | OS Package Manager | Base distro-packaged modules (`.deb`, `.rpm`) |

> **Why both `/opt/libsh` and `/usr/local/share/libsh`?** User scripts resolve via `$HOME/.local/share/libsh`, while root/`udev` scripts resolve via `/usr/local/share/libsh` (standard FHS system-wide install) or `/opt/libsh` (self-contained local install). You can omit `/usr/share/libsh` unless building/using `.deb`/`.rpm` system packages.

---

### 3. Usage Example, Output Warnings (`core/msg`) and Composable Cleanup Traps (`core/trap`)

In Bash, setting `trap 'cleanup_a' EXIT` followed later by `trap 'cleanup_b' EXIT` silently overwrites the first handler. `core/trap` provides a composable LIFO (last-in, first-out) cleanup stack so multiple libraries and your main script can register teardown callbacks independently without clobbering one another:

* **Solves Single-Trap Overwrites:** Multiple modules can call `trap_on_exit <fn>` safely in the same process.
* **LIFO Teardown Order:** Callbacks execute in reverse registration order, tearing down dependent resources cleanly (for example, stopping a background daemon before deleting its runtime directory).
* **Standardized Signal Forwarding:** Automatically installs `INT` (`exit 130`) and `TERM` (`exit 143`) traps so `Ctrl-C` and `kill` always run the full `EXIT` cleanup stack.
* **Exit-Code & Error Resilient:** Preserves the script's original exit status and ensures a failing command inside one callback never prevents earlier callbacks from running under `set -e`.

#### Usage Example

```bash
#!/usr/bin/env bash           # MacOS-friendly
set -euo pipefail             # optional, for the masochists :)

# My shiny new do-something-cool app (alright, alright, it's a script)

. path/to/LibSH/libsh.bash    # load LibSH - sets LIBSH_HOME and LIBSH_PATH if not overridden

, . core/trap core/msg        # import library modules, '.' is alias of 'source'

TMP_DIR="\$(mktemp -d)"
cleanup_tmp() { rm -rf -- "\$TMP_DIR"; }

trap_on_exit cleanup_tmp      # using core/trap

msg_error "Well well," "well, how the things," "cool..."
```

---

### 4. Writing Library Modules & Nested Dependencies
Place `libsh guard && return 0` at the top of every library file so it can never be parsed twice—even if sourced directly via `.` as well as imported via `libsh source`.

Inside nested libraries, use `libsh source` for public cross-folder modules and `libsh source --rel` for private sibling helpers:

```bash
# audio/faderport.bash
libsh guard && return 0

libsh source core/msg          # load public cross-folder dependency
, . --rel _codecs              # load private sibling helper (audio/_codecs.bash or .sh)

audio_convert() {
	msg_info "Converting track" "$1"
	_codec_run_ffmpeg "$1"
}
```

If you later move `audio/` to `plugins/audio/`, `, . --rel _codecs` continues working without touching a single line of code.

---

### 5. Module Variable Scoping (`declare -g`)

Because `libsh source` (and `, .`) executes inside a shell function call stack, any `declare` statement inside a module without the `-g` flag creates a **function-local variable** that is destroyed as soon as `libsh source` returns.

* **Always use `-g` for module-level arrays and associative arrays.**

    # Correct: persists in global scope after libsh source returns
    declare -ga my_list=( "one" "two" )
    declare -gA my_map=( [a]=1 [b]=2 )

    # Wrong: scoped locally to libsh() and disappears on return
    declare -a my_list=( "one" "two" )
    declare -A my_map=()

* **Plain assignments (`VAR=val`) and `readonly` are safe.** Standard assignments without `declare` (such as `DEFAULT_VOLUME=0` or `readonly FOO=1`) automatically bind to global scope unless inside a function.
* **Keep `local` inside functions.** Only omit `-g` when declaring variables inside a function body where local scope is intended.

---

### 6. Library Structure & Module Layout

LibSH favours a flat, top-level domain layout (in the LibSH project, in folder `lib/`) rather than deeply nested category trees:

* **Keep `core/` for universal primitives:** Foundational helpers such as `core/msg` and `core/env` live in `core/` so every script and higher-level module can rely on them with minimal typing.
* **Use flat top-level domain folders:** Domains like `audio/`, `video/`, `image/`, `shm/`, `text/`, and `web/` sit directly in `LIBSH_PATH`. A flat first-level layout gives an immediate overview with a plain `ls` and avoids unnecessary nesting (`media/audio/...`).
* **Split large modules with `_private` helpers first:** Before introducing subdirectories, factor internal helpers into underscore-prefixed sibling files (for example, `audio/_pw_nodes.bash`) and load them with `libsh source --rel _pw_nodes`.

---

### 7. Enabling Bash Completions

When `libsh.bash` is sourced in an interactive shell (for example, from your `~/.bashrc` or simply sourcing it), it automatically registers tab-completion for `libsh` and `,`. No extra setup is required.

If you do **not** source `libsh.bash` in your `~/.bashrc`—such as on a system-wide install—and you have **not** sourced `libsh.bash` manually, but you **still** want `libsh <Tab>` to autocomplete (even though subsequently pressing `<Enter>` will give a command not found error), you can enable on-demand completions via `bash-completion` by symlinking into your user completions directory:

```bash
DIR="\({XDG_DATA_HOME:-\)HOME/.local/share}/bash-completion/completions"
mkdir -p "\$DIR"
ln -s "\(LIBSH_HOME/etc/libsh.bash-completions" "\)DIR/libsh"
ln -s libsh "\$DIR/,"
```

---

## API Reference

### Environment Variables
* **`LIBSH_HOME`**: Resolved once (if not overidden), on `libsh.bash` load, to the canonical physical directory containing `libsh.bash`, then marked `readonly` and exported.
* **`LIBSH_PATH`**: Colon-delimited list of module search directories. If unset, defaults to `"$LIBSH_HOME/lib"` and is then exported.

### Core Commands (`libsh <command>` or `, <command>`)

#### `libsh source [-r|--recurse] [--rel] <library_or_module>...` / `, . [-r|--recurse] [--rel] <library_or_module>...`
Loads one or more libraries or module directories with zero-subshell caching. Extensions are inferred automatically for libraries (tries `.bash`, then `.sh`).
* **Library search (`libsh source core/msg`):** Searches directories in `LIBSH_PATH` in order. Use this for public libraries across folders to avoid brittle `../../` relative paths.
* **Module directory import (`libsh source core`):** Sources all non-hidden (`.*`), non-private (`_*`) libraries directly inside the `core/` directory (`-maxdepth 1`, sorted deterministically).
* **Recursive module import (`libsh source -r media` / `--recurse`):** Recursively sources all non-hidden, non-private libraries in the `media/` module hierarchy. Fails with `FATAL` if the target is not a module directory.
* **Caller-anchored search (`libsh source --rel _codecs`):** Resolves relative to the physical directory of the file calling `libsh source`. Ideal for private sub-libraries sitting alongside a parent library.

#### `libsh guard`
Zero-boilerplate include guard for library files. Computes the caller's canonical guard variable (see below) from `BASH_SOURCE` without subshells:
```bash
libsh guard && return 0
```
* Returns `0` if the file has already been included (causing the caller to return immediately).
* Sets the guard variable and returns `1` on first load so file execution proceeds.

#### `libsh locate [--rel] <asset_or_module>` / `, locate [--rel] <asset_or_module>`

Resolves an asset (such as a Python worker, template, or data file) or a shell module across `LIBSH_PATH`—or relative to the calling file with `--rel`—and prints its canonical physical path to `stdout` without sourcing it:

```bash
worker_py="$(libsh locate audio/fob-out.py)"
sibling_cfg="$(, locate --rel _settings.json)"
```

* **Global search (`libsh locate audio/fob-out.py`)**: Searches directories in `LIBSH_PATH` left-to-right. Matches explicit extensions or extensionless files directly, falling back to `.bash` then `.sh` if no exact match exists.
* **Caller-anchored search (`libsh locate -r _settings.json`)**: Resolves relative to the physical directory of the calling script or library.
* **Exit status**: Returns `0` when found, or `1` cleanly if missing or unreadable.

#### `libsh list loaded`
Prints `LIBSH_HOME`, `LIBSH_PATH`, and every loaded library in exact chronological load order.

#### `libsh list tree`
Prints the full deduplicated parent-to-child dependency graph (`caller -> target`) across all imports.

#### `libsh reload <module_or_path | --all>`
Evicts a module (or `--all` loaded modules in load order) from LibSH's internal caches, clears its non-readonly include guard variable, and re-sources it from disk.

##### Making Libraries Reload-Friendly
1. **Use `libsh guard && return 0`** (or plain non-readonly `_LIBSH_GUARD_*=1` in POSIX `.sh` files). Because `readonly` variables cannot be unset in Bash, `readonly` include guards will block `libsh reload`.
2. **Guard `readonly` constants** inside modules with `[[ -v VAR ]]` (Bash 4.2+) so re-sourcing does not emit `readonly variable` errors:
   ```bash
   [[ -v _C_ERR ]] || readonly _C_ERR=$'\033[1;31;40m'
   ```

---

### Standardized Guard Variable Naming Convention
For POSIX `.sh` libraries that cannot call `libsh guard` (or when inspecting guard state directly), LibSH maps any file path `<rel_path>` relative to its `LIBSH_PATH` root (falling back to `LIBSH_HOME`) as follows:
1. Strip the `.bash` or `.sh` extension (`core/msg.bash` -> `core/msg`).
2. Replace every non-alphanumeric character (`/`, `-`, `.`) with `_` and uppercase (`CORE_MSG`).
3. Prefix with `_LIBSH_GUARD_` -> **`_LIBSH_GUARD_CORE_MSG`**.

---

# Testing

For ShellCheck to resolve transitive `libsh source` imports (such as `bin/*` scripts relying on `lib/*` modules), `$LIBSH_HOME/bin/check-libsh` invokes the `bin/shellcheck` wrapper.
`LIBSH_HOME` and `LIBSH_PATH` are auto-configured relative to the repository root (`LIBSH_PATH="$LIBSH_HOME/lib"`) unless overridden in your environment.

Run the end-to-end checks from the repository root:

```bash
# Run ShellCheck lint, doc freshness check, and all test suites (auto-detected LIBSH_PATH)
./bin/check-libsh

# Strict mode for CI (fail instead of warn if shellcheck or shdoc is missing)
./bin/check-libsh --strict

# Run all test suites only (or target a single suite by name/path)
./bin/check-libsh test
./bin/check-libsh test test_libsh.bash
./tests/test_libsh.bash

# Run ShellCheck lint only (with -K|--keep-shadow-dir shadow retention, raw shellcheck flags, or LIBSH_PATH override)
./bin/check-libsh lint
./bin/check-libsh -K bin/fob
./bin/check-libsh lint -- -S warning
LIBSH_PATH="\$HOME/libsh/lib" ./bin/check-libsh -l

# Verify generated shdoc Markdown files are up to date
./bin/check-libsh docs
```

Create a git pre-commit hook to run checks and SPDX license verification automatically:

```bash
# Use the current project git pre-commit hook; from the LibSH git checkout root dir:
git config core.hooksPath etc/git-hooks
```

```bash
# Create a custom pre-commit hook:

cat << 'EOF' > .git/hooks/pre-commit
#!/usr/bin/env bash
set -euo pipefail

./bin/check-libsh

if command -v reuse >/dev/null 2>&1; then
	reuse lint
else
	printf 'WARN: reuse not installed; skipping SPDX license lint\n' >&2
fi
EOF
chmod +x .git/hooks/pre-commit
```

---

## Conventions & Suggestions
* **Suggestions are not absolutes.**
* **File extensions:** Libraries are internal rather than user-facing, so include extensions to assist editors, syntax highlighting, and linters (`ShellCheck`):
  * `.bash` for libraries requiring GNU Bash features.
  * `.sh` for POSIX-compliant shell libraries.
  * No extension for user-facing executables in `bin/`.
* **Avoid polluting the namespace:** In LibSH, where reasonable to do so, avoid short method names to not pollute the namespace convenient to users, e.g in `shm/state` instead of `get()` or even `state_get()`, use `shm_state_get()`.
* **Nameref variable naming (`local -n`):** In LibSH libraries, always name `local -n` reference variables using the leading-underscore, function-scoped pattern `_<funcname>_out` (e.g `local -n _float_to_micros_out="$1"`), or where funcname is short, include also module name `_<modname>_<funcname>_out` (e.g `local -n _audio_get_volume_out="$1"`). Single- and double-underscore prefix is a convention for private or internal variables and functions not meant to be called or used directly by users. In GNU Bash, passing a caller variable whose name matches the target `local -n` variable, triggers a circular nameref loop C-stack overflow (`SIGSEGV`). Using module- and function-name reference variable name scoping, makes accidental collisions with caller variables virtually impossible, eliminating the need for runtime name-collision guards and avoiding extra test + branching overhead in hot paths.

---

## Developer Utils

### `bin/shellcheck` — LibSH-Aware Static Linter Wrapper

`bin/shellcheck` wraps the system `shellcheck` binary so scripts using LibSH import constructs (`libsh source ...`, `, . ...`) can be linted cleanly—including full transitive dependency resolution (`app -> libA -> libB`)—without cluttering source files with `# shellcheck source=...` comments.

#### How It Works
* **Unified Shadow Hierarchy & Exact Line Numbers**: When given targets (or `-K`), `bin/shellcheck` constructs a single unified shadow directory in `$TMPDIR`, walks `LIBSH_PATH` in left-to-right priority order (preserving first-match precedence and `.bash` -> `.sh` extension fallback), and expands `libsh` / `,` import lines into single-line native `. "..."` statements via a single-pass `awk` filter. Keeping expansions on the original line guarantees 100% accurate line numbers and fast execution across large library trees.
* **Editor & CI Integration**:
  * **CI / Test Suite**: `./bin/check-libsh` calls `bin/shellcheck` automatically with zero extra configuration.
  * **Editors (VS Code, Neovim, Emacs, JetBrains)**: Prepend `$LIBSH_HOME/bin` to your `PATH` (or point your editor's `shellcheck.executablePath` setting to `bin/shellcheck`). Supports unsaved editor buffers via stdin (`-`) and machine-readable formats (`-f json1`, `-f gcc`).
* **Inspecting the Flattened Library Tree**: Pass `-K` (`--keep-shadow-dir`) to retain the generated shadow directory after linting and print its path—useful for debugging import resolution or inspecting a flattened, standalone copy of your active `LIBSH_PATH` hierarchy:

```bash
bin/shellcheck -K bin/fob
```

---

### `bin/gen-docs` — `shdoc` API & CLI Reference Generator

`bin/gen-docs` extracts structured `shdoc` comment blocks (`@file`, `@brief`, `@description`, `@arg`, `@stdout`, `@stderr`, `@exitcode`, `@example`) across the repository and compiles them into SPDX-licensed Markdown reference files.

#### Generated Outputs
* **`docs/reference.md`** *(Library API Reference)*: Combines `libsh.bash` with all `.bash` and `.sh` modules discovered under `lib/` (sorted deterministically), separated by horizontal rules.
* **`docs/cli-apps.md`** *(CLI Tools Reference)*: Aggregates documentation for executable utilities in `bin/` (such as `bin/fob`, `bin/zudio`, `bin/shellcheck`, and `bin/gen-docs`).

#### Prerequisites & Usage
In order to push changes upstream, requires [`reconquest/shdoc`](https://github.com/reconquest/shdoc) (`v1.4`, written in `gawk`) to be installed and available in `PATH` for generation of reference docs:

```bash
# Install reconquest/shdoc v1.4 (requires gawk and make)
git clone --depth=1 --branch v1.4 --recurse-submodules --shallow-submodules \
  https://github.com/reconquest/shdoc /tmp/shdoc
sudo make -C /tmp/shdoc install

# Regenerate documentation files
bin/gen-docs

# Verify generated docs are up to date (exits 1 if stale; ideal for CI)
bin/gen-docs check
bin/gen-docs --check
```

---

## Manual Doc Generation
For a single file:
```bash
shdoc < libsh.bash > tmp-reference.md
shdoc < libsh.bash | glow
```

For a full reference:
```
{
  shdoc < libsh.bash
  find lib -type f \( -name '*.bash' -o -name '*.sh' \) | sort | while IFS= read -r f; do
    printf '\n---\n\n'
    shdoc < "$f"
  done
} > tmp-reference.md
```

---

## License

This project is triple-licensed under your choice of:

* **GNU General Public License v3.0 or later** ([LICENSE-GPL](LICENSE-GPL) or https://www.gnu.org/licenses/gpl-3.0.txt)
* **GNU Lesser General Public License v3.0 or later** ([LICENSE-LGPL](LICENSE-LGPL) or https://www.gnu.org/licenses/lgpl.txt)
* **MIT License** ([LICENSE-MIT](LICENSE-MIT) or https://choosealicense.com/licenses/mit/)

You may use, modify, and distribute this library under the terms of any one of these licenses.

