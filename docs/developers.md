<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# LibSH Developer Guide

This guide covers developer shell workflows, repository-only CLI tools, testing, pre-commit hooks, and library coding conventions for **LibSH**.

---

## 1. Developer Shell Workflows (`~/.bashrc`)

When developing LibSH itself while also using a local user installation (`~/.local/share/libsh`) day-to-day, you need an effortless way to switch between:
1. **Normal terminals (daily use):** Loads your installed `~/.local/share/libsh`.
2. **Development terminals:** Loads your active Git checkout (`git rev-parse --show-toplevel`) — including new terminal tabs (`<Ctrl+Shift+T>`), D-Bus terminal servers (`gnome-terminal`, `kgx`), `xterm`, and Linux VTs.
3. **Clean terminals:** Starts a pristine Bash session with no LibSH variables or functions loaded (`cleanshell` or `libsh-env none`).

### Option: Recommended `libsh-env` Setup (Multi-Tab & XDG State Persistence)
Source `etc/libsh.bashrc` from your install prefix or repo checkout as a one-liner in `~/.bashrc` (it automatically resolves its paired `bin/libsh-env` across raw checkouts and FHS installs):

```bash
. ~/.local/share/libsh/etc/libsh.bashrc   # Installed to ~/.local, just load it thanks
. ~/dev/libsh/etc/libsh.bashrc            # Repo at ~/dev/libsh, just load it thanks
```

To customize `LIBSH_PATH` or clean up site state across mode switches, define `libsh_env_post_load` / `libsh_env_post_unload` in `~/.bashrc` before sourcing `etc/libsh.bashrc` (or copy the expanded block from `etc/libsh.bashrc` or `etc/libsh.bashrc-verbose`):

```bash
# Optional: customize LIBSH_PATH or clean up custom state on mode load/unload
libsh_env_post_load() { export LIBSH_PATH="$HOME/dev/my-modules:$LIBSH_PATH"; }
#libsh_env_post_unload() { unset MY_CUSTOM_LIB_VAR; }

# Bootstrap LibSH (locates + loads paired bin/libsh-env + calls `libsh-env init`)
. ~/.local/share/libsh/etc/libsh.bashrc

# Open a fresh, completely clean shell with no preloaded LibSH (without altering saved state)
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH -u LIBSH_DIRTY LIBSH_MODE=none bash'
```

* **Daily use outside a repo (`auto`):** Loads `~/.local/share/libsh` (falling back to `/opt/libsh`, `/usr/local/share/libsh`, or `/usr/share/libsh`).
* **Working inside a LibSH checkout (`dev` or `auto`):** Detects `git rev-parse --show-toplevel` and loads your dev checkout automatically.
* **Directory-tracking mode (`libsh-env .` or `libsh-env dir`):** Walks upward from `$PWD` to find a LibSH root (`libsh.bash` + `lib/`), normalizing `LIBSH_MODE` to `dev`, `local`, `opt`, or `usr` if it matches a standard location, or `dir` otherwise.
* **Cozy shorthand syntax (`load` is optional):** You can run `libsh-env dev`, `libsh-env local`, `libsh-env .`, `libsh-env ../other-libsh`, or `libsh-env -q dev` directly without typing `load`.
* **Cross-terminal persistence:** `libsh-env` persists the active mode to `${XDG_STATE_HOME:-$HOME/.local/state}/libsh/mode` so new shells and `<Ctrl+Shift+T>` tabs opened via D-Bus terminal daemons inherit the active mode, while per-shell environment overrides (`cleanshell` or `LIBSH_MODE=opt bash`) take precedence without clobbering saved state.
* **Option: Pure-shell clean startup:** See **Section E** in `etc/libsh.bashrc-verbose` if you want `LIBSH_MODE=none` to skip sourcing `bin/libsh-env` entirely on shell startup.

> **Note on `LIBSH_DIRTY=1`:** Unloading or hot-swapping LibSH in-place via `libsh-env` sets `LIBSH_DIRTY=1` because Bash cannot automatically unset arbitrary functions or `readonly` globals created by previously sourced libraries. `bin/check-libsh` fails fast when `LIBSH_DIRTY=1` — open a new terminal tab (`<Ctrl+Shift+T>`) or run `cleanshell` before running tests or committing.

### Option: Minimal Manual `.bashrc` Guard (Without `libsh-env`)
If you prefer managing `LIBSH_NO_AUTO` directly in `~/.bashrc`:

```bash
# Load installed LibSH in normal interactive shells (unless LIBSH_NO_AUTO=1)
LIBSH_INSTALL="$HOME/.local/share/libsh/libsh.bash"
if [[ -z "${LIBSH_NO_AUTO:-}" && -r "$LIBSH_INSTALL" ]]; then
	. "$LIBSH_INSTALL"
fi

# Replace current shell with a clean shell with no preloaded LibSH
alias cleanshell='exec env -u LIBSH_HOME -u LIBSH_PATH LIBSH_NO_AUTO=1 bash'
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
# Run all checks (unit/integration tests, doc freshness, ShellCheck, SPDX REUSE)
./bin/check-libsh

# Pre-commit / CI mode: export exact Git staging index and fail if optional linters are missing
./bin/check-libsh --staged --strict

# Run individual stages
./bin/check-libsh test
./bin/check-libsh test test_libsh-env.bash
./bin/check-libsh lint bin/fob lib/core/msg.bash
./bin/check-libsh docs
./bin/check-libsh reuse
```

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

## 4. Library Structure, Naming & Coding Conventions

* **File extensions:**
  * `.bash` for libraries requiring GNU Bash 4.3+ features.
  * `.sh` for POSIX-compliant shell libraries (use `_LIBSH_GUARD_<PATH>=1` instead of `libsh guard`).
  * No extension for user-facing executables in `bin/`.
* **Flat domain folders:** Keep `core/` for universal primitives (`core/msg`, `core/trap`) and place domain modules (`audio/`, `video/`, `shm/`, `vcs/`) directly under `lib/`. Factor internal helpers into underscore-prefixed sibling files (`_helper.bash`) loaded with `libsh source --rel _helper`. Use sub-modules (sub-folders) where sensible (`lib/audio/ctrl/faderport_v1.bash`).
* **Namespace hygiene:** Prefix public functions with their module/domain name (e.g., `shm_state_get()` rather than `get()`) to avoid collisions in user shells.
* **Nameref variable naming (`local -n`):** Name every `local -n` reference variable `_<funcname>_out` (or `_<modname>_<funcname>_out` when `<funcname>` is short) to prevent GNU Bash circular nameref `SIGSEGV` collisions without runtime string comparisons.
* **Shell compatibility (`cd` and `CDPATH`):** Avoid `cd --` (unsupported in Bash < 5.3); normalize leading-dash paths (`[[ "$dir" == -* ]] && dir="./$dir"`) and `unset CDPATH` inside subshells that capture `cd` output.
* **Reload-friendly guards:** Use `libsh guard && return 0` at the top of modules and guard `readonly` constants with `[[ -v VAR ]] || readonly VAR=...` so `libsh reload` works cleanly.
* **On-demand completions without sourcing `libsh.bash`:** If you do not load `libsh.bash` in `~/.bashrc` but still want `bash-completion` to autoload completions on `<Tab>`:

```bash
DIR="${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion/completions"
mkdir -p "$DIR"
ln -s "$HOME/.local/share/libsh/etc/libsh.bash-completions" "$DIR/libsh"
ln -s libsh "$DIR/,"
```
