<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH — The GNU Bash Library Loader
[![CI](https://github.com/zenaan/libsh/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zenaan/libsh/actions/workflows/ci.yml)
[![REUSE status](https://api.reuse.software/badge/github.com/zenaan/libsh)](https://api.reuse.software/info/github.com/zenaan/libsh)
[![License: GPL-3.0 / LGPL-3.0 / MIT](https://img.shields.io/badge/License-GPL--3.0%20%7C%20LGPL--3.0%20%7C%20MIT-blue.svg)](#license)
[![Bash 5.0+](https://img.shields.io/badge/%23!%2Fusr%2Fbin%2Fenv%20bash-5.0%2B-1f425f.svg?logo=gnubash&logoColor=white)](https://www.gnu.org/software/bash/)
[![ShellCheck](https://img.shields.io/badge/ShellCheck-passing-brightgreen.svg?logo=gnubash&logoColor=white)](https://www.shellcheck.net/)<br> <!-- LIBSH-VERSIONS:START --> <sub>*Latest:* <kbd><em>LibSH v0.5.2</em></kbd> <kbd><em>libsh-env v0.6.11</em></kbd> <kbd><em>shellcheck v0.1.0</em></kbd> <kbd><em>gen-docs-libsh v0.2.0</em></kbd> <kbd><em>check-libsh v0.2.0</em></kbd> <kbd><em>fob v0.4.0</em></kbd> <kbd><em>zudio v0.4.0</em></kbd></sub> <!-- LIBSH-VERSIONS:END -->

**LibSH** zero-fork, cozy library, module and asset dependency loader and tracker<br>
_Another Sound℗ GNU Tech℠ Level Up™ FTFW®™©_

LibSH for GNU Bash 5.0+: load + track shell libraries (`.bash`/`.sh` files), modules (dirs) & locate assets (other files) in `LIBSH_PATH` (hierarchical, deterministic, symlink-aware, circular-dependency guarding); fast 0-fork, 0-deps, cozy + lean, performance first, end-to-end test suite. ... a tidy little thing.

Motivated by yearnings for "at least half decent" Bash module support, and the immediate itch scratching of connecting a PreSonus FaderPort Classic V1 MIDI control surface device to a Linux Carla effects host rack. LibSH version 1 never made it public - too many rabbit holes enticed me down a POSIX-only implementation, array libs and a shell-syntax function header parser (which naturally turns into a full parse). So after a couple years, that was too big to reign in. So this is effectively LibSH2, with a strict focus on robust and hardened 'core' functionality - and I've been using AI assistance to belt it out quickly as well as learn how to rein in that rabbit-holin', multiple simultaneous path pounding beast! Can be an assist, but ya gotta put a strong leash on it. Be off wid ya now. Go on! Git!

* **Zero-dependency, strict-mode core:** `libsh.bash` requires no external binaries and runs cleanly under fail-fast strict mode (`set -euo pipefail`) by default.
* **Cozy environment:** Build your `LIBSH_PATH` library hierarchy; defaults to `$LIBSH_HOME/lib` with `LIBSH_HOME` auto-detected on load.
* **Cozy ergonomics, git-style routing & zero-friction environment switching:** Source `libsh.bash` (or let `libsh-env` manage it automatically across shells/terminal tabs) and import libraries (files) and modules (dirs containing libraries) via the `libsh` dispatcher or the cozy `,` shorthand (`source` or `.` idiom), e.g. `, . core/msg audio/pw` — complete with tab-completion and zero global namespace pollution.
* **Lean & performance-first:** Only actively used modules included, new modules on a "being used, is safe and performant" basis —elegance is welcome where performance is never sacrificed.
* **Zero-fork runtime & near-zero startup overhead:** `libsh.bash` resolves `LIBSH_HOME` automatically via pure-Bash parameter expansion (using at most **one subshell** only when resolving symlinks or relative `..` segments), while include guards (`libsh guard && return 0`) and cached imports execute 100% in-process with zero forks.
* **Multi-key zero-fork caching (`_LIBSH_REQ_TARGET` & `_LIBSH_LOADED`):** The first `libsh source` caches the request key, canonical path, and logical stem so every subsequent load anywhere in the dependency graph resolves immediately with **zero subshells, zero loops, and zero disk stats**.
* **Pure-Bash canonicalization & symlink deduplication:** Resolves symlinks across directory and file components via built-in `cd -P` only when symlinks or `.`/`..` segments are present — avoiding external `realpath` forks while ensuring two symlinked paths to the same physical file are never parsed twice.
* **Nested hierarchies & safe path handling:** Supports arbitrary folder trees (`core/`, `audio/`) alongside caller-relative imports (`libsh source --rel`), safely handling leading-dash paths across every cd and path operation.
* **Zero-subshell circular dependency detection:** Tracks in-flight imports via an active load stack (`_LIBSH_LOADING` & `_LIBSH_LOAD_STACK`) separate from completed loads, aborting immediately with the exact import chain (e.g., `alpha.bash -> beta.bash -> alpha.bash`) and cleaning up stack state on failure.
* **Zero-fork discovery, `shdoc` introspection & live hot-reloading:** Browse available libraries across `LIBSH_PATH` (`libsh search -r -d`), inspect `@brief` summaries and full per-function `@arg`/`@exitcode` signatures in pure Bash without external forks (`libsh doc` / `libsh info` — including allow-listed text/script assets via `etc/scannable-exts.conf` with binary hardening), audit exact chronological load order (`libsh list loaded -d`), view parent-to-child import trees (`libsh list tree`), inspect `LIBSH_PATH` search priority and shadowed module overrides (`libsh list paths`, `libsh search -v`, `libsh status <target> -v`), check per-library/asset versions (`libsh status <target>`), or reload modified libraries live during development (`libsh reload`).
* **POSIX `.sh` support:** Defaults to `.bash` module load and falls back cleanly to `.sh`.
* **Hostile-shell & interactive REPL hardened:** Verified against custom interactive `cd()` wrappers, `CDPATH` collisions, active aliases (`expand_aliases`), custom `IFS`/`shopt` settings, and live `bash -i` PTY sessions (`tests/test_interactive.bash`).
* **Super-DRY, zero-polling event multiplexing, locking & suspend/resume (`core/event`, `sys/power`, `core/lock`):** Build ultra-low-CPU background daemons in pure Bash without `read -t` polling loops — `core/event` multiplexes tagged streams (`TICK`, `TIMER`, `CMD`, custom feeders) over an anonymous kernel-scheduled FIFO with clean `ps` labels and automatic LIFO teardown, `sys/power` hooks into `org.freedesktop.login1` (`PrepareForSleep`) with a `systemd-inhibit --mode=delay` lock and `power_suspend_ack` handoff so hardware/state quiesces cleanly before sleep and restores immediately on wake (see [`etc/templates/suspend-aware-daemon-template.bash`](etc/templates/suspend-aware-daemon-template.bash)), and `core/lock` provides single-instance `flock` locking with `--replace` handoff.
* **Pure-Bash path helpers, version predicates & Git describe utilities (`fs/path`, `core/semver`, `vcs/git`):** Canonicalize paths safely across symlinks, `..` segments, `CDPATH`, and leading `-*` names (`path_resolve`, `path_walk_up`, `path_is_within`), compare dotted version strings (`semver_lt`, `semver_ge`, `semver_cmp`), and format clean `+<commits>-g<sha>[-dirty]` suffixes (`vcs_git_describe_suffix`).
* **GPLv3 / LGPLv3 / MIT triple licensed:** Our intention is clear, our conscience knows good from evil, and we choose to do good, and not evil.

---

## Core Foundations (The Three Pillars)

LibSH keeps its core deliberately minimal, providing the three essential primitives every non-trivial Bash script needs:

1. **Library & Module Loader (`libsh.bash`):** Fast, zero-fork-on-hit library resolution (`libsh source`), relative helper imports (`libsh source --rel`), include guards (`libsh guard`), interactive reloading (`libsh reload`) and asset finding (`libsh locate`).
2. **Structured Messaging (`core/msg`):** Stream-aware, theme-adaptive (`dark`/`light` + `NO_COLOR`/`FORCE_COLOR`) diagnostic logging (`msg_info`, `msg_warn`, `msg_error`, `msg_debug`, `msg_cmd`) and clean termination (`msg_fatal -e <code>`).
3. **Composable Cleanup (`core/trap`):** A LIFO `EXIT` cleanup stack (`trap_on_exit`) with automatic `INT`/`TERM` signal forwarding so multiple modules can register teardown handlers without overwriting one another.

---

## Quick Install

Clone the repository and install **core** (which installs `libsh.bash`, `lib/`, `docs/`, `etc/templates/`, completions, `etc/libsh.bashrc`, and `libsh-env`) or **all** (which also installs the bundled audio utilities `fob` and `zudio`) into `~/.local` by default:

```bash
git clone https://github.com/zenaan/libsh
cd libsh

# Source libsh-env, load the checkout, and install core LibSH + libsh-env into ~/.local
. bin/libsh-env
libsh-env load dev    # canonical env load
libsh-env dev         # cozy alternative env load
libsh install core

# Or install everything (core + zudio + fob)
libsh install all
```

*(Supports `--prefix /opt/libsh`, `--destdir`, `-f|--force`, `-n|--dry-run`, and `libsh uninstall`. The install manifest tracks `# libsh-env:` (environment manager version), `# version:` (LibSH version) and `# components:` headers to report fresh installs, upgrades, and component changes, and requires `-f|--force` before downgrading; see [docs/reference.md](docs/reference.md) for full options).*

---

## Shell Setup (`~/.bashrc` / `~/.profile`)

Optional lifecycle hooks (not invoked if you don't use `libsh-env`):

```bash
# Optional lifecycle hooks (only invoked when using `libsh-env`):
#libsh_env_post_load()     { export LIBSH_PATH="$HOME/dev/my-libs:$LIBSH_PATH"; MYVAR=1; }   # use
#libsh_env_post_unload()   { unset MYVAR; }   # clean up custom env on unload/switch
# Optionally customize LIBSH_PATH _before_ LibSH is loaded (don't use it!):
#libsh_env_pre_load()      { export LIBSH_PATH="$HOME/dev/my-libs:/.$2/lib"; }   # don't use!
```

One-liners to load LibSH (via `libsh-env`) in `.bashrc`:

```bash
# Choose 1:
[[ -r "$HOME/.local/share/libsh/etc/libsh.bashrc" ]] && { . "$HOME/.local/share/libsh/etc/libsh.bashrc"; }   # robust version
. ~/.local/share/libsh/etc/libsh.bashrc   # Installed to ~/.local, just load it thanks
. ~/dev/libsh/etc/libsh.bashrc            # Repo at ~/dev/libsh, just load it thanks
```

Alternative if you prefer invoking `bin/libsh-env` directly (without sourcing `{libsh_dir/}etc/libsh.bashrc`):

```bash
if [[ -r "$HOME/.local/bin/libsh-env" ]]; then
	. "$HOME/.local/bin/libsh-env"
	libsh-env init -q "$@"
fi
```

Add optional `cleanshell` aliases to `.bashrc`:

```bash
# Open a fresh, completely clean sub-shell with no preloaded LibSH (without altering saved `mode`):
alias cleanshell='env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
# Replace the current shell process with a clean shell:
alias cleanshell-replace='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
```

See `{libsh_dir/}etc/libsh.bashrc-verbose` for alternative versions with some explanations.

### How `LIBSH_HOME` and `LIBSH_PATH` Work
* **Automatic detection & export:** Loading `libsh.bash` (e.g via `libsh-env` bootstrap) automatically resolves `LIBSH_HOME` to the physical directory containing `libsh.bash`, initializes `LIBSH_PATH="$LIBSH_HOME/lib"`, and **exports both** into your environment.
* **Extend `LIBSH_PATH` to add your external libraries:** Extend your LibSH library with local modules by prepending or appending to `LIBSH_PATH` in `~/.bashrc` after loading LibSH. If using `libsh-env` (e.g by sourcing `{libsh_dir/}etc/libsh.bash`) then customize `LIBSH_PATH` in the post load hook shell function `libsh_env_post_load() { ...; }` in your `.bashrc`:

```bash
# Optional: customize LIBSH_PATH with local/external libs:
libsh_env_post_load() {
	export LIBSH_PATH="$HOME/dev/my-bash-modules:$LIBSH_PATH"
}
```

* **Developing on LibSH itself?** See the [Developer Guide (`docs/developers.md`)](docs/developers.md) for switching between your local install, Git checkout, and clean shells (`cleanshell` alias and `libsh-env none`).

---

## Instant Gratification: Interactive & Script Usage

### 1. Tempting Interactive Term Inspection
LibSH is ready at your fingertips with full tab-completion (`<Tab>`):

```bash
# Download it if you haven't yet:
DL_DIR="$HOME/dev/libsh"
mkdir -p "$DL_DIR"
git clone https://github.com/zenaan/libsh/ "$DL_DIR"

# If not yet in your .bashrc, slurp it right into your shell:
. "$DL_DIR"/bin/libsh-env

# Gimme dat LibSH:
libsh-env "$DL_DIR"

# Where we at?
libsh-env
libsh-env init
libsh-env auto
libsh-env status
, status

# Built-in quick reference & manual
, help             # grouped command overview
, man              # full manual (paged via $PAGER on a TTY)
, man ls           # subcommand details (same as `, help ls`)

# Discover available libraries & modules across LIBSH_PATH and inspect shdoc metadata
, search -r -d
, doc core/msg
, info core/msg --full
, status core/msg -d

# Import structured messages and inspect what's loaded (with @brief docs, origins & shadows)
, . core/msg
, ls . -d
, ls paths

# Emit theme-aware status & diagnostic messages right from your prompt
msg_info "Deploying" "staging cluster"
msg_warn "Cache miss" "falling back to upstream"

# Locate/resolve a bundled asset, module or library path across LIBSH_PATH
# (flat by default, -r recursive, -f fuzzy, -E regex)
, locate audio/fob-bridge.py         # simple exact path within in LIBSH_PATH
, locate -r -f fob-bridge.py         # -r recurse, -f fuzzy substring
, locate -r -f -i FOB-BRIDGE         # ... and -i ignore case
, locate -r -E '^audio/.*\.py$'   # -E POSIX extended regular expression

# Inspect loaded libraries (flat by default, -r recursive, or filtered by module prefix)
, ls .
, ls -r . audio
, ls all

# Query or assert minimum versions (core, library, module, or asset) & inspect declared requirements
, version
, version core/msg
, version core/
, min-version 0.4.4
, version --min 0.1.0 core/
, version --reqs

# Inspect or switch your active LibSH environment across shells/terms
libsh-env status

# If you like it and you want it then you really oughta have it:
, install core        # by default installs in FHS format to `~/.local/{bin, share/libsh}`
, install core help   # details, details
```

### 2. `libsh` Subcommand Quick Reference
*(All options, including `help`|`-h`|`--help`, are position-independent before `--`; `,` is a built-in alias for `libsh` and `.` is an alias for `source`.)*

| Subcommand | Options | Description |
| :--- | :--- | :--- |
| **`source` (`.`)** | `-r`, `--rel`, `-o` | Load libraries (`.bash` -> `.sh` fallback) or module directories (flat by default, `-r\|--recurse` recursive, `--rel` caller-relative, `-o\|--optional` skip missing). |
| **`locate`** | `-r`, `--rel`, `-f`, `-E`, `-i`, `-0` | Resolve an asset, module, or library path across `LIBSH_PATH` (flat by default, `-r\|--recurse`, `--rel`); `-f\|--fuzzy` matches literal substrings, `-E\|--regex` matches POSIX ERE (`-i` ignore-case, `-0` NUL-delimited). |
| **`search`** | `-r`, `-a`, `-A`, `-d`, `-v`, `-E`, `-i`, `-0` | Browse available libraries (and top-level modules in flat mode) across `LIBSH_PATH` respecting shadow precedence (`-r` recursive, `-a\|--all` includes `_*`, `-A\|--assets` includes non-shell assets, `-d\|--doc` `@brief`, `-v\|--verbose\|--full` shadows & functions, `-E\|--regex` POSIX ERE, `-0\|--null` NUL-delimited). |
| **`doc` (`info`)** | `-r`, `-v`, `-a`, `-A`, `-0`, `--rel` | Print zero-fork `shdoc` metadata, `@brief` summary, load/asset state, and function list for `libsh`, a library, an allow-listed text asset (`etc/scannable-exts.conf`), or a module directory merged across `LIBSH_PATH` (`-r\|--recurse` traverses sub-modules, `-v\|--verbose\|--full` expands descriptions and signatures, `-a\|--all` includes `_*`, `-A\|--assets` includes assets, `-0\|--null` NUL-delimited). |
| **`list` (`ls`)** | `-r`, `-d`, `-v`, `-0` | Inspect loaded files (`.`\|`sourced`), dependency edges (`tree`), or `LIBSH_PATH` origins and shadows (`paths`), or `all` (`-d\|--doc` `@brief`, `-v\|--verbose\|--full` expanded). |
| **`status`** | `-d`, `-v`, `-r`, `-a`, `-A`, `-0` | Print `LIBSH_*` runtime summary, or inspect specific libraries/modules/assets (load or `[asset]` state, `@version` / `<MOD>_VERSION`, path, `-d\|--doc` / `-v\|--verbose\|--full` origin, shadows & metadata, `-a\|--all`, `-A\|--assets`, `-0\|--null`). |
| **`guard`** | — | Zero-fork include guard placed at the top of libraries (`libsh guard && return 0`). |
| **`reload`** | `--core`, `--all` | Hot-reload core (`--core`\|`libsh`), a single library (`<lib>`), or core followed by all loaded libraries (`--all`), setting `LIBSH_DIRTY=1`. |
| **`install`** | `--prefix`, `--destdir`, `-f`, `-n` | Install components (`all`, `core`, `zudio`, `fob`) into `--prefix` (default `~/.local`), tracking `.libsh-manifest` and requiring `-f\|--force` on downgrades. |
| **`uninstall`** | `--prefix`, `--destdir`, `-q` | Remove installed files recorded in `.libsh-manifest` and prune empty directories. |
| **`env`** | — | Print `LIBSH_VERSION`, `LIBSH_DIRTY`, `LIBSH_HOME`, and `LIBSH_PATH` `KEY=VALUE` lines. |
| **`version`** | `--min`, `--reqs` | Print `$LIBSH_VERSION` (or a library, module, or asset's version), assert and record a minimum required version (`libsh version --min <ver> [target]` / `libsh min-version <ver> [target]`), or list recorded requirements (`--reqs`). |
| **`help` / `man`** | `-v`, `-h` | Show grouped command overview (`help`), subcommand details (`help <cmd>` / `man <cmd>`), or full paged manual (`help -v` / `man`). |

> **Trailing `/` Module Disambiguation:** When a library (`foo.bash`) and a module directory (`foo/`) share the same name, extensionless `foo` resolves to the library across `source`, `locate`, `doc`/`info`, `status`, and `version`. Append a trailing slash (`foo/`) to target the module directory explicitly.

---

### 3. Simple "Quick Hack" Script

```bash
#!/usr/bin/env bash

. "$HOME/.local/share/libsh/libsh.bash"
, . core/msg

readonly APP_NAME="${0##*/}"
target="not sure"

msg_info "Starting" "$APP_NAME" "on target: $target"
msg_text "Ooh, it's about to get interesting.."
```

---

### 4. Production & Distributed Scripts (Standard Fallback Chain)
For distributed apps or root/`udev` scripts that may run without an interactive `~/.bashrc` (and also do not need `libsh-env`), use the standard fallback chain:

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

# Import libraries (or whole modules) using either cozy shorthand idiom or canonical forms:
, . core/msg               # idiomatic
libsh source core/trap     # canonical

msg_info "Starting cool encoder" "v1.0"
```

#### Path Priority Order

| Prio | Path | Managed By | Purpose |
| :--- | :--- | :--- | :--- |
| **1** | `$LIBSH_HOME` | User / Project | Active development, testing, and per-project overrides |
| **2** | `${XDG_DATA_HOME:-$HOME/.local/share}/libsh` | User | User-installed personal libraries |
| **3** | `/usr/local/share/libsh/` | Local Admin | Site-wide manual installs and local overrides |
| **4** | `/opt/libsh/` | Third-Party / Admin | Self-contained bundle or root/`udev` scripts |
| **5** | `/usr/share/libsh/` | OS Package Manager | Base distro-packaged modules (`.deb`, `.rpm`) |

---

### 5. Bundled Repo & FHS Prefix Apps (`bin/`)
For executables shipped inside LibSH (`{libsh_dir/}bin/<app>`) or installed into an FHS prefix (`<prefix>/bin/<app>` + `<prefix>/share/libsh`), resolve `libsh.bash` relative to `${BASH_SOURCE[0]}` (see [`etc/templates/app-script-template.bash`](etc/templates/app-script-template.bash) for a standard CLI starter, or [`etc/templates/suspend-aware-daemon-template.bash`](etc/templates/suspend-aware-daemon-template.bash) for a zero-polling, suspend-aware background daemon template):

```bash
#!/usr/bin/env bash
set -euo pipefail

_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
if [[ -r "${_self%/*}/../libsh.bash" ]]; then
	. "${_self%/*}/../libsh.bash"
elif [[ -r "${_self%/*}/../share/libsh/libsh.bash" ]]; then
	# shellcheck source=/dev/null
	. "${_self%/*}/../share/libsh/libsh.bash"
else
	printf 'FATAL: unable to locate libsh.bash\n' >&2
	exit 1
fi
unset _self

libsh source core/msg core/trap

...
```

---

### 6. Composable Cleanup Traps (`core/trap`)
In Bash, setting `trap 'cleanup_a' EXIT` followed later by `trap 'cleanup_b' EXIT` silently overwrites the first handler. `core/trap` provides a LIFO (last-in, first-out) cleanup stack with automatic `INT`/`TERM` signal forwarding:

```bash
#!/usr/bin/env bash           # macOS-friendly
set -euo pipefail             # optional, for the masochists :)

. "${LIBSH_HOME:-$HOME/.local/share/libsh}/libsh.bash"
, . core/trap core/msg

TMP_DIR="$(mktemp -d)"
cleanup_tmp() { rm -rf -- "$TMP_DIR"; }

trap_on_exit cleanup_tmp

msg_error "Well well," "well, how the things," "cool..."
```

---

### 7. Writing Your Own Libraries & Modules
> **Terminology:**
> * **library** — a single `.bash` or `.sh` file, e.g. `core/msg`.
> * **module** — a directory of libraries, e.g. `core`, `audio`.
> * **asset** — a non-library file.

* **Per-module metadata annotation (`lib/<module>/.module.bash`):** Each module directory may include a dot-prefixed `.module.bash` file declaring `# @file <module>/.module.bash`, `# @version X.Y.Z`, `# @brief ...`, `# @description ...`, and `[[ -v <MOD>_VERSION ]] || readonly <MOD>_VERSION="X.Y.Z"`. It is skipped by `libsh source` and read automatically by `libsh doc`, `libsh status`, `libsh search -d`, `libsh version`, and `bin/gen-docs-libsh`. `lib/<module/.module.sh` is also supported for POSIX compliant module metadata annotation.

Place `libsh guard && return 0` at the top of every library file so it can never be parsed twice. Use `libsh source` for public cross-folder libraries/modules and `libsh source --rel` for private sibling helpers (`_helper.bash`):

```bash
# @file lib/audio/convert_ding.bash
# @version 0.1.0
# @brief Basic LibSH library example "Convert audio tracks using bundled codecs"

libsh guard && return 0   # LibSH loader library re-load guard boilerplate

# Reload-safe readonly vars - useful for rapid/REPL development using `libsh reload audio/convert_ding`
[[ -v AUDIO_CONVERT_DING_VERSION ]] || readonly AUDIO_CONVERT_DING_VERSION="0.1.0"

# If you want to require a minimum version:
# (Note: satisfied constraints are recorded in _LIBSH_MIN_VERSIONS and can be inspected via libsh version --reqs and libsh status.)
libsh min-version 0.1.0 core/ || exit

libsh source core/msg     # load public cross-folder dependency (canonical form)
, . --rel _codecs         # load private sibling helper (audio/_codecs.bash or .sh) (idiomatic form)

DING="$(libsh locate sounds/ding.mp3)"   # locate asset "ding.mp3" in LIBSH_PATH

audio_convert() {
	msg_info "Converting track" "$1"   # print a message using core/msg function
	_codec_run_ffmpeg "$1"             # call a function inside _codecs
}

audio_convert "$DING"
```

* **Optional site/platform overrides (`-o` | `--optional` | `--if-exists`):** Use `libsh source -o <lib_or_dir>` (or `--rel -o _optional_helper`) for optional site hooks or platform-specific libraries or modules — skips missing files cleanly without aborting — while still failing fast if an existing file has a syntax error, circular dependency, or non-zero exit during sourcing.

#### Library Variable Scoping (`declare -g`)
Because `libsh source` runs inside a shell function, always pass `-g` for library-level arrays and associative arrays (`declare -ga my_list=(...)`, `declare -gA my_map=(...)`). Plain assignments (`FOO=1`, `readonly BAR=2`) bind globally automatically.

#### Structured Exit Codes (`libsh`)
`libsh` returns distinct non-zero exit codes so scripts can distinguish missing files from load failures:
* **`0`:** Command succeeded (including `help`, `version`, and `-o|--optional` skipped targets).
* **`1`:** Invalid usage, unknown subcommand/option, interactive `--rel` misuse, or downgrade refusal.
* **`2`:** Requested library, module directory, asset, core file, or install manifest not found.
* **`3`:** Circular dependency detected while sourcing libraries.
* **`4`:** Sourced library exited or returned non-zero during load.

---

## Bundled User Tools

In addition to the core `libsh.bash` loader and `lib/` modules, assets and libraries, LibSH ships user-facing utilities in `bin/` (see [docs/cli-apps.md](docs/cli-apps.md) for full CLI reference):

### Environment Manager
| Script | Description |
| :--- | :--- |
| [`bin/libsh-env`](bin/libsh-env) | Interactive LibSH environment manager for users and developers — switch between `auto`, `dev`, `local`, `opt`, `usr`, `dir`, `none`, or any `<dir>` (including `.`) across interactive shells/terminals, inspect status, and guard against dirty shell states. |

### Audio & Hardware Utilities
| Script | Description |
| :--- | :--- |
| [`bin/zudio`](bin/zudio) | PipeWire/ALSA and Carla audio control CLI with YAML-driven parameter inspection (`zudio status`, `zudio get`, `zudio <param_id>`), multi-unit conversion, channel chooser, mute, volume, pan, and compressor toggles. |
| [`bin/fob`](bin/fob) | Connect a PreSonus FaderPort Classic V1 MIDI control surface device to a Carla effects host rack on Linux. |

---

## Documentation & Contributing

* **[API Reference (`docs/reference.md`)](docs/reference.md):** Generated `shdoc` documentation for `libsh.bash` and all `lib/` libraries.
* **[CLI Tools Reference (`docs/cli-apps.md`)](docs/cli-apps.md):** Generated `shdoc` usage for user and developer executables in `bin/`.
* **[Developer Guide (`docs/developers.md`)](docs/developers.md):** Developer shell workflows (`cleanshell`, `libsh-env`), repo tooling (`check-libsh`, `shellcheck`, `gen-docs-libsh`), conventions, pre-commit setup, and the [`libsh` subcommand semantics & target resolution comparison matrix](docs/developers.md#5-libsh-subcommand-semantics-target-resolution--comparison-matrix).
* **[CI & Versioning Guide (`docs/ci-and-contributing.md`)](docs/ci-and-contributing.md):** GitHub Actions CI pipeline, SPDX/REUSE rules, and release tagging.
* **[Vital Coding Rules & Conventions (`docs/vital-coding-rules.md`)](docs/vital-coding-rules.md):** Critical rules re namerefs, zero-subshell hot paths, `set -euo pipefail` safety, audio tools and drivers design, YAML schema conventions, using Freedesktop standards and not Linux desktop-specific APIs where possible, and Conventional Commits preference.
* **[Audio Architecture Overview (`docs/audio-architecture.md`)](docs/audio-architecture.md):** End-to-end audio subsystem design, zero-polling `fob` event multiplexer, `zudio` CLI/UI roadmap, and declarative YAML surface-driver architecture.

---

## License

This project is triple-licensed under your choice of:

* **GNU General Public License v3.0 or later** ([LICENSE-GPL](LICENSE-GPL) or https://gnu.org)
* **GNU Lesser General Public License v3.0 or later** ([LICENSE-LGPL](LICENSE-LGPL) or https://gnu.org)
* **MIT License** ([LICENSE-MIT](LICENSE-MIT) or https://choosealicense.com)

You may use, modify, and distribute this project's files under the terms of any one of these licenses.
