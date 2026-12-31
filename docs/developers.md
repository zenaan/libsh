<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH Developer Guide

This guide covers developer shell workflows, repository-only CLI tools, testing, pre-commit hooks, and library coding conventions for **LibSH**.

---

## 1. Developer Shell Workflows (`~/.bashrc`)

When developing LibSH itself while also using a local user installation (`~/.local/share/libsh`) day-to-day, you need an effortless way to switch between:
1. **Normal interactive shells/terminals (daily use shells):** Load your installed `~/.local/share/libsh`.
2. **Development shells:** Load your active Git checkout (`git rev-parse --show-toplevel`) — new shells including terminal tabs (`<Ctrl+Shift+T>`), D-Bus terminal servers (`gnome-terminal`, `kgx`), `xterm`, and Linux VTs.
3. **Clean shells/terms:** Start a pristine shell with no LibSH variables or functions loaded (`cleanshell` alias, or `libsh-env none` then open a new shell).

### Option: Recommended `libsh-env` Setup (Multi-Tab & XDG State Persistence)
Source `~/.local/share/libsh/etc/libsh.bashrc` (or `~/dev/libsh/etc/libsh.bashrc`, optionally passing a preferred default mode such as `local` or `dev`), or copy the snippet from `etc/libsh.bashrc` or `etc/libsh.bashrc-verbose` into `~/.bashrc`:

```bash
# Edit library path in the post-load hook function:
# libsh_env_post_load() { export LIBSH_PATH="$HOME/dev/my-libs:$LIBSH_PATH"; }
# ... then bootstrap LibSH (loads bin/libsh-env; runs libsh-env init -q "$@"; optional default mode: $1)
. ~/.local/share/libsh/etc/libsh.bashrc
```

Or create an inline bootstrap block in `~/.bashrc`:

```bash
# Tweak LIBSH_PATH:
#libsh_env_post_load() { export LIBSH_PATH="$HOME/dev/my-libs:$LIBSH_PATH"; }
#libsh_env_post_unload() { ...; }   # post unload hook

# Bootstrap LibSH
if [[ -r "$HOME/.local/bin/libsh-env" ]]; then
	. "$HOME/.local/bin/libsh-env"      # load LibSH environment manager
	libsh-env init -q "$@"              # restore saved mode (or default/auto) quietly
fi

# Open a fresh, completely clean shell with no preloaded LibSH (without altering saved state)
alias cleanshell='env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
```

 > NOTE: There is a corresponding `libsh_env_pre_load()`, which runs (if defined) when LibSH is about to load (skipped for `none`) - allows overriding `LIBSH_HOME` and `LIBSH_PATH` prior to LibSH being loaded, which is generally not useful — use `libsh_env_post_load()` instead to modify `LIBSH_PATH`!

#### `libsh-env init [-q|--quiet] [default_mode]` vs. `libsh-env load <mode>`

| Aspect | `libsh-env load <mode>` | `libsh-env init [-q\|--quiet] [default_mode]` |
| :--- | :--- | :--- |
| **Primary intent** | Interactive user command to actively switch modes now. | `.bashrc` startup command to restore the session's active/saved mode. |
| **Mode precedence** | Always uses `<mode>` (ignores `LIBSH_MODE` and XDG state). | `LIBSH_MODE` env → XDG state file → `[default_mode]` → `auto`. |
| **Console output** | Prints `INFO: libsh-env: loaded mode ...` (unless `-q`). | Always quiet when loading; prints an `INFO:` hint when mode is `none` unless `-q` is passed. |
| **State persistence** | Persists the resolved mode to XDG state. | Persists the resolved mode to XDG state (consistent with `load`). |

* **`init` means "resume if known, otherwise initialize with `[default_mode]`":** Opening a new shell (e.g `<Ctrl+Shift+T>`) or subshell restores whatever mode you already chose (`LIBSH_MODE` or saved XDG state), and only falls back to `[default_mode]` (default: `auto`) on a brand-new setup where no state exists yet.
* **`load` means "switch right now":** Running `libsh-env load <mode>` (or `libsh-env <mode>`) overrides whatever was saved and updates the persisted mode for future shells.
* **Consistent persistence:** Both `load` and `init` keep `LIBSH_MODE` and `${XDG_STATE_HOME:-$HOME/.local/state}/libsh/mode` in sync (except when `LIBSH_MODE=none` is passed via `cleanshell`, which starts a pristine session without overwriting your saved mode).
* **Daily use outside a repo (`auto`):** Loads `~/.local/share/libsh` (falling back to `/opt/libsh`, `/usr/local/share/libsh`, or `/usr/share/libsh`).
* **Working inside a LibSH checkout (`dev` or `auto`):** Detects `git rev-parse --show-toplevel` and loads your dev checkout automatically.
* **Directory-tracking mode (`libsh-env dir`):** Walks upward from `$PWD` to find a LibSH root (`libsh.bash` + `lib/`), normalizing `LIBSH_MODE` to `dev`, `local`, `opt`, or `usr` if it matches a standard location, or `dir` otherwise.
* **Cozy shorthand syntax & path pinning (`load` is optional):** You can run `libsh-env dev`, `libsh-env local`, `libsh-env .` (pins the resolved canonical LibSH root for `$PWD`), `libsh-env /opt` (resolves FHS prefixes), `libsh-env ../other-libsh`, or `libsh-env -q dev` directly without typing `load`.
* **In-place self-upgrade (`libsh-env upgrade` / `reload`):** Re-sources `bin/libsh-env` from the active or specified target without setting `LIBSH_DIRTY=1` (refuses downgrades unless `-f` | `--force` is passed); Note `libsh-env upgrade` (and `reload`) and `libsh-env status` append `+<commits>-g<sha>[-dirty]` when inspecting a Git checkout ahead of a release tag, and hint when `$PWD` is inside a different LibSH tree or when `libsh.bash` on disk is newer (`libsh reload libsh`), also checked by `libsh install`, override with `-f`|`--force`.
* **Cross-shell persistence:** `libsh-env` persists the active mode to `${XDG_STATE_HOME:-$HOME/.local/state}/libsh/mode` so new `<Ctrl+Shift+T>` tabs opened via D-Bus terminal daemons inherit the active mode, while per-shell environment overrides (the `cleanshell` and `cleanshell-replace` aliases, or `LIBSH_MODE=opt bash`) take precedence without clobbering saved state.
* **Option: Pure-shell clean startup:** See section `E.` in `etc/libsh.bashrc-verbose` if you want `LIBSH_MODE=none` to skip sourcing `bin/libsh-env` entirely on shell startup.

> **Note on `LIBSH_DIRTY=1`:** Unloading or hot-swapping LibSH in-place via `libsh-env` sets `LIBSH_DIRTY=1` because Bash cannot automatically unset arbitrary functions or `readonly` globals created by previously sourced libraries. `bin/check-libsh` fails fast when `LIBSH_DIRTY=1` — open a new shell/terminal, or subshell with `cleanshell`, or replace the current shell process in-place with `cleanshell-replace`, before running tests or committing.

### Option: Minimal Manual `.bashrc` Guard (Without `libsh-env`)
If you prefer managing `LIBSH_NO_AUTO` directly in `~/.bashrc`, and NOT including the `libsh-env` LibSH environment manager:

```bash
# Load installed LibSH in normal interactive shells (unless LIBSH_NO_AUTO=1)
LIBSH_INSTALL="$HOME/.local/share/libsh/libsh.bash"
if [[ -z "${LIBSH_NO_AUTO:-}" && -r "$LIBSH_INSTALL" ]]; then
	. "$LIBSH_INSTALL"
fi

# Open a fresh, completely clean sub-shell with no preloaded LibSH (without altering saved state):
alias cleanshell='env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
# Replace the current shell process with a clean shell:
alias cleanshell-replace='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
```

In a dev workflow with the Minimal Manual option:
1. Open a terminal and run `cleanshell`.
2. `cd` into your LibSH checkout and run `. ./libsh.bash` to test your working tree.

---

## 2. Developer-Only Tools (`bin/`)

The following scripts in `bin/` are repository development and CI utilities (not installed as end-user binaries by `libsh install`):

| Script | Purpose |
| :--- | :--- |
| [`bin/check-libsh`](../bin/check-libsh) | Unified test suite, `shdoc` freshness, `LIBSH_ENV_VERSION` check, ShellCheck, and SPDX REUSE verification runner (supports `--staged` and `--strict`). |
| [`bin/shellcheck`](../bin/shellcheck) | LibSH-aware `shellcheck` wrapper that expands `libsh source` / `, .` imports into a unified shadow tree with 1:1 line numbers. |
| [`bin/gen-docs-libsh`](../bin/gen-docs-libsh) | Generates and verifies `docs/reference.md` and `docs/cli-apps.md` from `shdoc` annotations (supports `--staged` and `--check`). |

### `bin/check-libsh` — Unified Verification & Staged Pre-Commit Runner
`bin/check-libsh` automatically unsets any inherited `LIBSH_HOME` and `LIBSH_PATH` at startup so it always tests its own repository checkout:

```bash
# Run the hostile-shell & interactive PTY REPL suite (supports -v|--verbose for some transcript details):
./tests/test_interactive.bash -v

# Run all checks (unit/integration tests, doc freshness, ShellCheck, SPDX REUSE)
./bin/check-libsh

# Pre-commit / CI mode: export exact Git staging index and fail if optional linters are missing
./bin/check-libsh --staged --strict

# Run individual stages (test paths auto-select `test` mode)
bin/check-libsh -<TAB>  # Tab complete options by typing a hyphen/dash then <TAB>
./bin/check-libsh test
./bin/check-libsh test -<TAB>
./bin/check-libsh test_shm-state.bash
./bin/check-libsh tests/test_libsh-env.bash
./bin/check-libsh lint bin/fob lib/core/msg.bash
./bin/check-libsh docs
./bin/check-libsh reuse
```

> **Tip (`-F` | `--fast`):** Pass `-F` (`./bin/check-libsh test -F`) during active local editing to run all test suites in a single shared Bash process with a combined summary. Keep the default isolated-process mode (`./bin/check-libsh --staged --strict`) for pre-commit hooks and CI so each suite runs in a clean shell.

### `bin/shellcheck` — LibSH-Aware Static Linter Wrapper
* **Unified Shadow Hierarchy & Exact Line Numbers:** Builds a single shadow directory in `$TMPDIR`, walks `LIBSH_PATH` left-to-right, and expands `libsh` / `,` imports into single-line `. "..."` statements via `awk` so ShellCheck reports exact line numbers across transitive imports (`app -> libA -> libB`).
* **Editor Integration:** Point your editor's `shellcheck.executablePath` setting to `bin/shellcheck` (supports unsaved buffers via `-` and `-f json1` / `-f gcc`).
* **Inspecting the Flattened Tree:** Pass `-K` (`--keep-shadow-dir`) to retain and inspect the generated shadow directory:

```bash
./bin/shellcheck -K bin/fob
```

### `bin/gen-docs-libsh` — `shdoc` API & CLI Reference Generator
Requires [`essentialkaos/shdoc`](https://github.com/essentialkaos/shdoc) (`v1.4+`) in `PATH`:

```bash
# Regenerate docs/reference.md and docs/cli-apps.md from working tree
./bin/gen-docs-libsh

# Regenerate from staged Git index only
./bin/gen-docs-libsh --staged

# Verify docs are up to date (exits 1 if stale)
./bin/gen-docs-libsh --check
```

---

## 3. Git Pre-Commit Hook Setup

Enable the repository's tracked pre-commit hook (`etc/git-hooks/pre-commit`), which runs `./bin/check-libsh --staged --strict` before every commit:

```bash
git config core.hooksPath etc/git-hooks
```

---

## 4. Module & Library Structure, Naming & Coding Conventions

* **File extensions:**
  * `.bash` for libraries requiring GNU Bash 5.0+ features.
  * `.sh` for POSIX-compliant shell libraries (use `_LIBSH_GUARD_<PATH>=1` instead of `libsh guard`).
  * No extension for user-facing executables in `bin/`.
* **Flat module (purpose domain) folders:** Keep `core/` for universal primitives (`core/msg`, `core/trap`) and place domain modules (`audio/`, `video/`, `shm/`, `vcs/`) directly under `lib/`. If desired, factor internal helpers into underscore-prefixed sibling files (`_helper.bash`) loaded with `libsh source --rel _helper`. Use sub-modules (sub-folders) where sensible (e.g `lib/audio/ctrl/faderport_v1.bash` where `audio/ctrl` contains the MIDI controller surface drivers).
* **Namespace hygiene:** In general, prefix public functions with their `module_library_...` name (e.g., `shm_state_get()` rather than `get()`) to avoid collisions in user shells (minimize namespace pollution).
* **Nameref variable naming (`local -n`):** Name every `local -n` reference variable `_<funcname>_out` (or `_<modname>_<funcname>_out` when `<funcname>` is short) to prevent GNU Bash circular nameref `SIGSEGV` collisions without runtime string comparisons.
* **Canonical path & traversal helpers (`fs/path`):** In applications and tooling under `bin/` or domain modules under `lib/` (outside self-contained `libsh.bash` and `bin/libsh-env`), prefer `path_resolve`, `path_dir`, `path_base`, `path_walk_up`, and `path_is_within` from `lib/fs/path.bash` over ad-hoc `readlink -f` or `cd -P` subshells.
* **Shell compatibility (`cd` and `CDPATH`):** Avoid `cd --` (unsupported in Bash < 5.3); normalize leading-dash paths (`[[ "$dir" == -* ]] && dir="./$dir"`) and `unset CDPATH` inside subshells that capture `cd` output.
* **Reload-friendly guards:** Use `libsh guard && return 0` at the top of libraries and guard `readonly` constants with `[[ -v VAR ]] || readonly VAR=...` so `libsh reload` works cleanly.
* **Library & asset `shdoc` headers (`@brief`, `@version`, `@example`, `<MOD>_<LIB>_VERSION`, `etc/scannable-exts.conf`):** Start every library under `lib/` (and self-describing text/script assets such as `.py` workers whose extensions are listed in `etc/scannable-exts.conf`) with `# @file`, `# @version X.Y.Z`, and `# @brief ...` lines (separated from the SPDX header by a standard blank line) followed by a reload-safe version constant (`[[ -v CORE_MSG_VERSION ]] || readonly CORE_MSG_VERSION="0.1.0"`). Both `shdoc` (`docs/reference.md`) and `libsh`'s built-in zero-fork introspection (`libsh doc`, `libsh search -d`, `libsh list -d`, and `libsh status <target>`) read these headers directly while skipping binary/NUL files. (Enforced automatically by `./bin/check-libsh versions`; see [Version Metadata Policy](ci-and-contributing.md#version-metadata-policy-bincheck-libsh-versions).
* **Per-module metadata (`lib/<module>/.module.bash`):** Place a `.module.bash` file inside each module directory (e.g., `lib/core/.module.bash`, `lib/audio/.module.bash`) containing `# @file <module>/.module.bash`, `# @version X.Y.Z`, `# @brief ...`, `# @description ...`, and `[[ -v <MOD>_VERSION ]] || readonly <MOD>_VERSION="X.Y.Z"`. Because `.module.bash` is dot-prefixed, `libsh source` and `libsh install` never treat it as a regular library, while `libsh doc <module>`, `libsh status <module>`, `libsh search -d`, and `bin/gen-docs-libsh` read it automatically for module-level version and summary metadata. (For a module containing a POSIX-compliant library or shadow library, add a corresponding `.module.sh` metadata file.)
* **On-demand completions without sourcing `libsh.bash`:** If you do not load `libsh.bash` in `~/.bashrc` but still want `bash-completion` to autoload completions on `<Tab>`:

```bash
DIR="${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion/completions"
mkdir -p "$DIR"
ln -s "$HOME/.local/share/libsh/etc/libsh.bash-completions" "$DIR/libsh"
ln -s libsh "$DIR/,"
```

* **Optional imports (`-o` | `--optional` | `--if-exists`):** Use `libsh source -o <lib_or_dir>` (or `--rel -o _helper`) for optional site hooks or platform-specific modules. Missing targets are skipped with exit status `0`, whereas files that exist on disk still fail fast on syntax, circular-dependency, or runtime load errors.
* **Structured exit codes (`libsh.bash`):** Preserve distinct exit codes when adding or modifying `libsh` subcommands by propagating inner status with `|| return` (or `|| return $?`) instead of `|| return 1`:

  | Exit Code | Meaning | Example Triggers |
  | :--- | :--- | :--- |
  | **`0`** | Success | Normal completion, `help`/`version`, or `-o|--optional` skipped target. |
  | **`1`** | Usage / Argument Error | Unknown option/subcommand, `--rel` in interactive shell, or downgrade without `--force`. |
  | **`2`** | Not Found | Missing library/module/asset (`source`, `locate`, `reload`, `uninstall`, and `doc`|`info`, `status <target>` and `search <query>` with no matches), missing core file, or missing manifest (`uninstall`). |
  | **`3`** | Circular Dependency | Import cycle detected in `_libsh_commit_and_source`. |
  | **`4`** | Module Load Failure | Syntax error or non-zero `return`/`exit` inside a sourced library. |

* **Test suite naming (`tests/`):** Name library test suites `tests/test_<module>-<library>.bash` to match `lib/<module>/<library>.bash` (e.g., `tests/test_core-msg.bash`, `tests/test_shm-state.bash`), and top-level tool/feature suites `tests/test_<name>.bash` (e.g., `tests/test_libsh-env.bash`, `tests/test_interactive.bash`).
* **Shared test helpers (`tests/_test_helpers.bash`):** Source `tests/_test_helpers.bash` in every test suite (`test_parse_args "$@"`, `assert_eq`, `assert_ne`, `assert_contains`, `assert_not_contains`, `test_pass`, `test_fail`, `test_summary`).
  * Argument order puts the description first (`assert_eq "1. label" "$expected" "$actual"`).
  * Every suite automatically supports `-v | --verbose` (`log_verbose`, `log_verbose_output`) and works seamlessly with both isolated runs and `./bin/check-libsh test -F`.
  * Avoid top-level `readonly` constants in `tests/test_*.bash` suites so multiple suites can share a single Bash process under `-F | --fast`.
* **Numbered Test Groups (`# Test 1. ...`) & Sub-Assertions (`1a.`, `1b.`):** Prefix every logical test section header in `tests/test_*.bash` with `# Test <N>. <Title>` so sections are immediately searchable, and label every assertion inside that group sequentially (`1a. ...`, `1b. ...`, `2a. ...`) so test failures pinpoint the exact section and check at a glance.

* **Interactive shell hardening (`builtin` & `command`):** Prefix `cd` with `builtin cd -P` (normalizing leading-dash paths via `[[ "$dir" == -* ]] && dir="./$dir"` and `unset CDPATH` instead of `cd --`, which requires Bash 5.3+) and prefix external utilities (`find`, `sort`, `readlink`, `sed`, `head`, `install`, `rm`, `rmdir`) with `command` (plus `LC_ALL=C` on `sort`) in sourced libraries so user functions and aliases cannot hijack them.
* **App bootstrap conventions (`bin/` & `etc/templates/app-script-template.bash`):**
  * **Repo-only dev tools (`bin/check-libsh`, `bin/gen-docs-libsh`):** `unset LIBSH_HOME LIBSH_PATH` and source `. "${_self%/*}/../libsh.bash" && unset _self` so tools never accidentally run against a globally installed LibSH.
  * **Distributable / installable apps (`bin/zudio`, `bin/fob`):** Check `[[ -r "${_self%/*}/../libsh.bash" ]]` first (in-repo / `/opt/libsh`) with `elif [[ -r "${_self%/*}/../share/libsh/libsh.bash" ]]` fallback (using `# shellcheck source=/dev/null` on the FHS branch so `bin/shellcheck` still follows `../libsh.bash`).

---

## 5. `libsh` Subcommand Semantics, Target Resolution & Comparison Matrix

Because `libsh` spans **code execution** (`source`, `reload`), **path resolution** (`locate`), **library discovery** (`search`), **runtime auditing** (`list`/`ls`, `status`), and **metadata introspection** (`doc`/`info`), subtle differences in how targets and flags behave are deliberate and follow consistent rules.

### A. Execution vs. Inspection (Why `source` Differs from `search` / `doc` / `status`)
* **Execution commands (`libsh source`, `libsh reload`)** resolve **one concrete target** (either the first matching library file or the first matching module directory in `LIBSH_PATH`). When given a module directory (e.g. `, . core`), `source` loads only the files inside that winning directory—it never merges files from lower-priority `LIBSH_PATH` roots, preventing stale or unreferenced files in fallback directories from executing unexpectedly.
* **Inspection & discovery commands (`libsh search`, `libsh doc`/`info`, `libsh status`)** answer *"what is available to my shell across `LIBSH_PATH`?"*. When inspecting a module directory (`libsh doc core`, `libsh status core -v`), they **merge member libraries across all matching `<dir>/<module>` roots in `LIBSH_PATH`**, letting higher-priority roots override lower-priority stems while still showing non-overridden libraries from lower-priority roots.

---

### B. Target Resolution Rules (`module/lib` vs. Extensions vs. Absolute Paths)

| Target Form | `source` / `reload` | `locate` | `search` | `doc` / `info` & `status` |
| :--- | :--- | :--- | :--- | :--- |
| **Explicit trailing slash**<br>(`core/`, `collide/`) | **Module-only:** sources non-hidden, non-`_` `.bash`/`.sh` files in the **first** matching `<dir>/core/` directory (even when `core.bash` exists alongside it). | **Module-only:** resolves the **first** matching `<dir>/core/` directory path (never matches `core.bash`). | Substring filter (`*core/*`) across all `LIBSH_PATH` roots. | **Module-only:** inspects/merges module directory `<dir>/core/` across `LIBSH_PATH` even when `core.bash` exists alongside it. |
| **Extensionless stem**<br>(`core/utils`) | Checks `.bash` then `.sh` across `LIBSH_PATH` (first match wins), falling back to module directory `core/utils/` if no file matches. With `-v` / `paths`, cross-extension `.sh` shadows are tracked. | Checks `core/utils.bash`, then `core/utils.sh`, then exact extensionless file `core/utils`, then module directory `core/utils/` across `LIBSH_PATH`. | Literal substring filter against relative paths (`*core/utils*`), or POSIX ERE when `-E|--regex` is passed. | Resolves `.bash` then `.sh` across `LIBSH_PATH` (falls back to directory if no file matches). `status -v` reports both same-extension and `.sh` shadows. |
| **Explicit extension**<br>(`core/utils.bash` or `audio/fob-bridge.py`) | Checks **only** that exact filename across `LIBSH_PATH` (no `.sh` fallback; `status -v` only reports shadows with that exact extension). | Checks **only** that exact filename across `LIBSH_PATH`. | Substring filter (`*core/utils.bash*`). | Resolves **only** that exact filename across `LIBSH_PATH`. Non-shell files display `[asset]` / `(asset)` state; extensions listed in `etc/scannable-exts.conf` (that pass the 512-byte NUL/control-char check) parse `# @file`, `# @version`, `# @brief`, and `# @description`. |
| **Module directory**<br>(`core`, `media`) | Sources non-hidden, non-`_` `.bash`/`.sh` files in the **first** matching `<dir>/<mod>` directory (flat by default; recursive with `-r`). | Resolves the **first** matching `<dir>/<mod>` directory path. | Substring filter (`*core*`) across all `LIBSH_PATH` roots. | Merges winning non-hidden, non-`_` `.bash`/`.sh` members across **all** matching `<dir>/<mod>` roots in `LIBSH_PATH` (flat by default; recursive with `-r`). |
| **Absolute file path**<br>(`/opt/custom/foo.bash`) | Bypasses `LIBSH_PATH` search and loads `/opt/custom/foo.bash` directly. | Bypasses `LIBSH_PATH` search and canonicalizes `/opt/custom/foo.bash`. | Not applicable (`search` scans `LIBSH_PATH` roots). | Inspects the file directly. If the path lies inside a `LIBSH_PATH` root, `status -v` still resolves its `[<origin>]` and `(shadows ...)`; otherwise origin is `[<direct>]`. |
| **Absolute directory path**<br>(`/opt/custom/mod`) | Loads files inside `/opt/custom/mod` directly (flat or `-r`). | Resolves canonical path of `/opt/custom/mod`. | Not applicable. | Inspects members directly inside `/opt/custom/mod` without merging `LIBSH_PATH`. |
| **Core keyword**<br>(`libsh` or `libsh.bash`) | `reload libsh` reloads `$LIBSH_HOME/libsh.bash` in-place (not used with `source`). | Resolves via `LIBSH_PATH` unless `$LIBSH_HOME` is on `LIBSH_PATH`. | Not in `LIBSH_PATH` by default. | Special-cased to inspect `$LIBSH_HOME/libsh.bash` directly (load state, `$LIBSH_VERSION`, `shdoc` functions). |

> **`.bash` vs. `.sh` Collision Rule:** Within any single `LIBSH_PATH` root or across roots, `.bash` always takes precedence over `.sh`. If both `foo.bash` and `foo.sh` are sourced in the same shell (e.g. `, . foo` followed by `, . foo.sh`), `libsh` emits `WARN: libsh skipping ".../foo.sh" (already satisfied by ".../foo.bash")` and skips re-sourcing.

> **Library vs. Module Collision (`foo` vs. `foo/`):** When both a library (`foo.bash` or `foo.sh`) and a module directory (`foo/`) exist at the same level, extensionless `foo` always resolves to the library (`foo.bash` -> `foo.sh`) across `source`, `locate`, `doc`/`info`, and `status`. Append a trailing slash (`foo/`) to explicitly target the module directory non-recursively (or use `-r foo` for recursive module loading).

> **Literal Substrings vs. POSIX ERE (`-E` | `--regex`):** By default, `libsh search` and `libsh locate -f` treat queries as literal substrings (so dots in filenames like `fob-bridge.py` match literally without escaping, and unquoted shell globs like `*` expand in the caller's shell before `libsh` sees them). Pass `-E` | `--regex` (always quote your pattern, e.g. `', search -r -E "^core/(msg|trap)\.bash$"'`) for POSIX Extended Regular Expression matching; invalid regex syntax fails fast with exit code `1` and a `FATAL` error message to stderr `>&2`.

> **`libsh version` & `min-version` Target Precedence:** `libsh version [--min <ver>] [target]` and `libsh min-version <ver> [target]` follow the exact same resolution rules as `doc`/`info` and `status`:
> - Omitted target or `libsh` / `libsh.bash` checks `$LIBSH_VERSION`.
> - Trailing `/` (`core/`, `collide/`) resolves strictly as a module directory via `<module>/.module.bash` or `<module/.module.sh` across `LIBSH_PATH` (even when a same-named `collide.bash` library exists).
> - Explicit file extension (`core/msg.bash`, `audio/fob-bridge.py`) resolves that library or allow-listed asset file.
> - Extensionless target (`core/msg`, `core`) checks `.bash` -> `.sh` -> `<exact asset file>` first, then falls back to `<module>/.module.bash` and `<module>/.module.sh`.

---

### C. Shared Flag Semantics (`-r`, `--rel`, `-v`, `-d`, `-a`, `-0`)

Flags are **position-independent** across all subcommands before `--`:

* **`-r` | `--recurse` (Flat by default everywhere):**
  * `source -r <dir>`: Recursively sources subdirectories under `<dir>` (without `-r`, only top-level files in `<dir>` are sourced). Fails with exit code `2` if `<dir>` is a file rather than a directory.
  * `locate -r <name>` / `locate -r -f <substr>`: Searches subdirectories under each `LIBSH_PATH` root (without `-r`, `locate -f` only checks `-maxdepth 1`).
  * `search -r`: Traverses nested subdirectories across `LIBSH_PATH` (without `-r`, `search` lists only top-level libraries in each root).
  * `list -r` (`ls -r`): Includes loaded libraries nested `>1` level deep relative to `LIBSH_PATH` (or relative to an optional `<prefix>` filter).
  * `doc -r` / `status -r <dir>`: Traverses nested subdirectories when inspecting a module directory.
* **`--rel` (Caller-relative resolution—scripts/libraries only):**
  * Available on `source --rel`, `locate --rel`, and `doc`/`info --rel`.
  * Resolves targets relative to `${BASH_SOURCE[0]}` of the calling library (skipping `libsh.bash` itself), bypassing `LIBSH_PATH`.
  * Exits with code `1` if invoked from an interactive shell (`<main>`).
* **`-v` | `--verbose` | `--full` (Origin, Shadows & Expanded Metadata):**
  * `status <target> -v`: Shows the winning `LIBSH_PATH` root `[<origin>]`, indented `(shadows <path>)` lines for every lower-priority (or same-root `.sh`) override, `@brief`, `@description`, and public function names.
  * `search -v`: Shows `[<origin>]`, `(shadows <path>)` lines, `@brief`, `@description`, and function names for every matching library.
  * `list loaded -v`: Expands `@brief`, `@description`, and public function names for loaded libraries (use `list paths` to see `[<origin>]` and `(shadows <path>)`).
  * `doc <target> -v`: Expands `@description` and full per-function `@arg` / `@stdout` / `@stderr` / `@exitcode` blocks.
* **`-d` | `--doc`:** Attaches the single-line `@brief` summary in `search -d`, `list -d`, and `status -d`.
* **`-a` | `--all`:** Includes private underscore-prefixed files (`_helper.bash`) and functions (`_fn`) in `search -a`, `doc -a`, and `status -a` (ignored by directory `source`, which always skips `_*` files so internal helpers must be loaded explicitly with `source --rel _helper`).
* **`-A` | `--assets`:** Includes non-shell assets (such as `.py` workers, `.json` configs, or `.md` files) alongside `.bash`/`.sh` libraries in `search -A`, `doc <dir> -A`, and `status <dir> -A`.
* **`-0` | `--null`:** Emits NUL-delimited canonical paths (`mapfile -d ''` / `xargs -0`) in `locate -0`, `search -0`, `list -0 loaded`, `status -0 <target>`, and `doc -0 <target>`. Cannot be combined with `-d` or `-v`.
* **`-E` | `--regex` (POSIX Extended Regular Expressions):** Available on `search -E` and `locate -E` (implies pattern scanning on `locate`, so `-f` is optional). Matches queries using Bash's native `=~` ERE engine, validates pattern syntax up front (exiting `1` on invalid regex), and honors `-i` | `--ignore-case` without leaking `shopt nocasematch`.

---

### D. Practical Side-by-Side Examples

```bash
# Suppose LIBSH_PATH="HOME/dev/my-libs:LIBSH_HOME/lib"
# where ~/dev/my-libs/core/utils.bash overrides \$LIBSH_HOME/lib/core/utils.bash,
# and ~/dev/my-libs/core/posix-only.bash overrides \$LIBSH_HOME/lib/core/posix-only.sh:

# 1. What will `, . core/utils` actually execute, and what does it shadow?
, status core/utils -v
# ->   core/utils               [not loaded]  (/home/me/dev/my-libs/core/utils.bash)  [/home/me/dev/my-libs]
# ->     (shadows /home/me/.local/share/libsh/lib/core/utils.bash)

# 2. Check cross-extension shadow (.bash winning over .sh in a lower root):
, status core/posix-only -v
# ->   core/posix-only          [not loaded]  (/home/me/dev/my-libs/core/posix-only.bash)  [/home/me/dev/my-libs]
# ->     (shadows /home/me/.local/share/libsh/lib/core/posix-only.sh)

# 3. Inspect a merged module directory across LIBSH_PATH vs. sourcing it:
, status core -v          # Lists merged members across BOTH roots (utils.bash, posix-only.bash, msg.bash, ...)
, doc core                # Lists merged members with @brief summaries
, . core                  # Sources ONLY files inside the winning ~/dev/my-libs/core/ directory

# 4. Inspect what is already loaded in the current shell:
, ls . -d                 # Chronological load order + @brief
, ls paths                # LIBSH_PATH priority list + [origin] + (shadows ...) for loaded files
, ls tree                 # Caller -> target dependency edges
, ls all                  # All three sections in one pass
