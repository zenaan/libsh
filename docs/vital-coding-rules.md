# LibSH Vital Coding Rules & Conventions

A concise reference of non-negotiable conventions, Bash traps, and architectural patterns for LibSH (`libsh.bash`, `bin/fob`, `bin/zudio`, and `lib/*`). Add to the below when new invariants are established.

---

## 1. GNU Bash 5.0+ & Nameref (`local -n`) Naming & Shadowing Rule

* **Target Shell:** LibSH targets **GNU Bash 5.0+** (relying on `local -n` namerefs, associative arrays `declare -gA`, and `${EPOCHREALTIME/./}` zero-subshell timestamps).
* **Why `local -n` Collides Silently in Bash:** In GNU Bash, `local -n ref="$1"` resolves the target variable name **dynamically in the callee's scope first**.
  * If the caller passes `my_func root` and `my_func` declares `local root=""`, Bash binds `ref` to `my_func`'s own `local root`—silently discarding the result and leaving the caller's `root` empty (or triggering a circular nameref coredump if the caller passes the same name as `ref`).
  * Existing test suites can pass while end-user code breaks whenever a user chooses a natural variable name (`root`, `dir`, `path`, `val`, `norm`, `out`, `res`, `result`, `sfx`).

* **Mandatory Output Nameref Naming Rule:** Always name every `local -n` output variable using its full module and function path:

      local -n _<module>[_<submodule>]_<funcname>_out="$1"

  *Examples:* `local -n _audio_scale_to_norm_out="$1"`, `local -n _vcs_git_root_out="$1"`.

* **Mandatory Callee Local Variable Prefixing:** Inside **any** function that declares a `local -n` parameter (and any helper function it calls directly), **every** `local` variable must carry a function- or library-scoped underscore prefix (e.g., `_vg_root`, `_vg_dir`, `_as_val`, `_ce_tag`). Never use bare common names (`local dir`, `local root`, `local out`, `local val`, `local ret`) in a function with a `local -n` parameter. Use `bin/check-libsh namerefs` to lint for this rule before commit.

---

## 2. Zero-Subshell Hot Paths & `set -euo pipefail` Safety

* **Zero Forks in Event Loops:** Never spawn `date`, `awk`, `sed`, `grep`, `aseqsend`, or `oscsend` inside real-time fader/MIDI/OSC paths. Populate caller variables via `local -n` and dispatch outbound MIDI/OSC through `AUDIO_MIDI_SEND_FN` / `AUDIO_OSC_SEND_FN` (`lib/audio/fob-bridge.py`).
* **`set -e` Guarding in Conditionals:** Under `set -euo pipefail`, a `case` arm or function whose final statement is a short-circuit `(( cond )) && cmd` exits `1` when `cond` is false and aborts the script. Always use explicit `if (( cond )); then ... fi` blocks for conditional actions.
* **Integer Flag Checks (`(( ${DEBUG:-0} > 0 ))`):** Prefer numeric arithmetic checks `(( ${DEBUG:-0} > 0 ))` over string equality `[[ "${DEBUG:-0}" == "1" ]]` for boolean/verbosity flags (`DEBUG`, `MSG_QUIET`, `OPT_VERBOSE`) so multi-level verbosity (`DEBUG=2`) works naturally and hot paths avoid string pattern matching. Always pair standalone `(( ... ))` guards with `|| return 0` or `if (( ... )); then ... fi` so a false (`1`) arithmetic exit never trips `set -e`, and keep flag values strictly numeric (`0`, `1`, `2`, ...).
* **ShellCheck Clean:** All scripts must pass `shellcheck` with zero warnings (e.g., separate `mkdir -p -- "$dir"` from `chmod 700 -- "$dir"` to avoid SC2174; quote prefix variables in parameter expansions `${var#"${prefix}"}` to avoid SC2295). LibSH provides `bin/shellcheck`, a drop in shellcheck wrapper supporting LibSH `libsh source mod/lib ...` library load commands.
* **Judicious `shellcheck disable` in Test Suites (`tests/`):** Production code (`libsh.bash`, `bin/*`, `lib/*`) should satisfy ShellCheck naturally without suppression directives except for known tool limitations (such as `SC2120` on optional-argument API functions). In `tests/test_*.bash`, prefer clear, readable test snippets—use targeted, line-scoped `# shellcheck disable=SC2016` (or similar) directives when a test intentionally passes single-quoted inner shell payloads (`bash -c '...'`), rather than contorting test assertions into hard-to-read quote-splicing gymnastics. Never apply broad file-wide disables or suppress genuine bugs.

---

## 3. Canonical Audio Parameter Units & Three-Bucket State Separation

* **Canonical Normalized Micro-Units (`0..1000000`):** All logical parameters inside `fob` live in `[0..1000000]` integer micro-units (`0.000000` to `1.000000` scaled by 10^6).
  * **Controller Drivers (`lib/audio/ctrl/*`):** Convert hardware resolution (10-bit fader, 7-bit encoder, OSC floats) to `0..1000000` on input and back on feedback.
  * **Host Adapters (`lib/audio/host/*`):** Convert `0..1000000` to target curves (`vol.linear_carla`, `vol.db_trim`, `pan.bipolar`, `bool`, `enum_range`, `enum_set`).

* **Three Storage Buckets (`STATE_DIR="${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-fob"`):**
  1. **Mapping Config (`$STATE_DIR/config.compiled.bash`):** Three-tier YAML (`lib/audio/types.yml` -> `lib/audio/defaults.yml` -> `~/.config/fob/config.yml`, example config in `etc/audio-example-config.yml`) compiled via `lib/core/yaml-compile.py` and atomically swapped (`mv -f`).
  2. **Logical Parameter State (`$STATE_DIR/state.env`):** Authoritative normalized values (`STATE`, `ACTIVE_SHADOW`), flushed per `state_flush` (`discrete`, `always`, `exit`).
  3. **Controller Hardware State (RAM / `ctrl.<dev_id>.env`):** Ephemeral hardware latches (`_fp_touched`, `_fp_msb`, `_fp_led_cache`, `_fp_last_norm`) keyed by surface alias (`fp1`, `fp2`).

---

## 4. Driver Purity & Hardware Quirk Documentation

* **Zero Persistence Policy in Drivers:** Controller drivers (`ctrl_<driver>_*`) never write `state.env` and never couple to Carla or PipeWire. High-frequency stream deferral (`fader_touch` hold counting and dirty-flag flushing) belongs strictly in the upper routing layer (`bin/fob`).
* **Multi-Instance Safe (`$dev_id` / `$host_id`):** Every driver and host adapter entry point takes the instance alias (`fp1`, `carla`) as `$1` and keys state associative arrays by that ID.
* **Recommendation — Document Hardware Quirks Inline:** When adding device-specific workarounds inside a driver (for example, the FaderPort Classic V1 two-pulse motor drive for single-step jumps >50% travel in `lib/audio/ctrl/faderport_v1.bash`), include a brief engineering comment directly above the workaround explaining *why* the hardware requires it. This keeps quirks encapsulated in the driver and helps future surface driver authors.

---

## 5. YAML Schema & Metadata Conventions

* **Reserved `_` Metadata Prefix:** Keys starting with `_` (such as `_description`) are introspection metadata, not config entries. Always skip them during schema validation and Bash iteration (`[[ "$k" == _* ]] && continue` in Bash; `not str(k).startswith("_")` in Python).
* **YAML 1.1 Booleans:** Unquoted `off` / `on` parse as booleans in PyYAML; `yaml-compile.py` normalizes them back to `"off"` / `"on"` in string-typed fields (`unassigned_button_led`, `button_modes`, `mode`, `led`).

---

## 6. Cross-Desktop Portability & Git Commits

* **Desktop Independence:** Where possible, never depend on desktop-specific D-Bus APIs (`org.gnome.*`). Rely on e.g PipeWire/WirePlumber (`wpctl`, `pw-cli`, `pw-link`), and FreeDesktop standards including XDG Base Directories (`$XDG_CONFIG_HOME`, `$XDG_RUNTIME_DIR`, `$XDG_STATE_HOME`), and FreeDesktop `.desktop` autostart.
* **Conventional Commits:** Use the Conventional Commits format (`feat(scope): ...`, `fix(scope): ...`, `refactor(scope): ...`, `docs(scope): ...`, `test(scope): ...`) with concise, imperative subject lines and bulleted bodies.

---

## 7. CLI Argument & Option Parsing (Position-Independent Flags)

* **Position-Independent Options & Targets:** All LibSH CLI entry points and subcommands (`libsh`, `bin/zudio`, `bin/fob`) should accept flags (`-v|--verbose`, `-V|--version`, `-q|--quiet`, `-H|--human-readable`, `--units`, etc.) in **any position** relative to subcommands and positional targets (e.g., `zudio list -v curves surfaces` and `zudio list curves surfaces -v` must behave identically), where sensible/ exceptions notwithstanding.
* **Single-Pass Separation Loop:** Parse `argv` in a `while (( $# > 0 ))` loop using `case "$1"`, collecting flags into local variables and appending non-flag arguments into a positional array (`local -a _args=()`), supporting `--` to terminate option scanning.
* **Multi-Target Chaining & Empty-Arg Introspection:**
  * Subcommands that inspect categories (`list`, `tree`) should support an explicit `all` keyword as well as multiple chained targets in one invocation (e.g., `zudio ls curves surfaces`).
  * Action subcommands invoked with **no target/value arguments** (e.g., `zudio shadow_cycle`, `zudio volume`, `zudio pan`) should display current values, valid ranges/sets, and available options rather than failing with a bare syntax error.

* **No Generic `core/args` Option Parser Library:** LibSH intentionally does **not** ship a declarative CLI option-parsing framework (`core/args`). In GNU Bash, a self-contained `while (( $# > 0 )); do case "$1" in ...` loop is ~25–35 lines, completely transparent, and handles domain-specific edge cases (such as `--` sub-tool forwarding in `bin/shellcheck` / `bin/check-libsh`, optional unit arguments in `bin/zudio`, and single-letter short-flag conventions) without DSL indirection or framework bloat. Complex multi-layered configuration belongs in YAML files processed ("compiled") by `core/yaml` rather than complex CLI flag parsers.

---

## 8. Kernel-Scheduled Event Loops, Feeders & Suspend/Resume (`core/event`, `sys/power`, `core/trap`)

* **Zero-Polling Multiplexed Event Loop (`lib/core/event.bash`):** Long-lived daemons must avoid `read -t` polling loops. Open an anonymous FIFO via `event_mux_open`, spawn background feeders via `event_spawn_feeder` (passing `EVENT_MUX_WFD` as `$1` and closing inherited `${lock_fd}` descriptors), and block in the kernel via `while event_read tag payload; do ... done`.
* **Honest `ps` Process Labels & Clean Signal Teardown:** Launch feeders with `exec bash -c '<fn> "$@"' "<app>:<role>" "$EVENT_MUX_WFD" ...` so `ps` shows the exact function, role ID, and arguments without extra wrapper subshells. Always trap `TERM` and `INT` inside feeders and reap child pipelines (`kill $(jobs -p) 2>/dev/null || true; exit 0`).
* **FIFO Feeder EOF Guard:** Any feeder reading from a named FIFO (`CMD` queue) must guard its outer loop (`while [[ -p "$fifo" ]]; do ... < "$fifo" || sleep 0.1; done`) so unlinking or transient open errors never trigger a 100% CPU spin loop.
* **Interruptible sleeps:** Feeder workers must never run bare foreground `sleep N` — always `exec sleep N` or `read -r _ < <(exec ...)` — so SIGTERM interrupts them immediately on `event_mux_close`.
* **System Suspend/Resume Delay Inhibitor (`lib/sys/power.bash`):** Use `power_watch_start` and `power_suspend_ack` instead of inline `gdbus`/`systemd-inhibit` boilerplate. Keep a single persistent `gdbus monitor` across sleep cycles (restarting it on sleep causes missed `PrepareForSleep (false,)` resume signals) and redirect `systemd-inhibit` stdout to `EVENT_MUX_WFD` (`systemd` >=254 closes FDs `>= 3` across `exec`).
* **LIFO Teardown Stack (`lib/core/trap.bash`):** Register module cleanup functions via `trap_on_exit` rather than overwriting `trap ... EXIT` directly, and never clear `trap - EXIT INT TERM` inside individual cleanup callbacks.
* **Subprocess Feeder LibSH Bootstrap (`event_spawn_feeder`):** Because `event_spawn_feeder` executes workers inside a fresh `exec bash -c` shell, exporting top-level library functions via `export -f` alone leaves internal `_private` helpers and module globals undefined. When a low-frequency worker (such as `_fob_feeder_cfg`) needs a LibSH module, source `"${LIBSH_HOME}/libsh.bash"` and run `libsh source <mod/lib>` once at worker startup—keeping module internals encapsulated while keeping the event loop completely zero-fork. See `bin/fob` `_fob_feeder_cfg()` for an example.

---

## 9. Module Directory Metadata & Version Checks (`lib/<module>/.module.bash`)

* **Every Module Directory Requires `.module.bash` and/or `.module.sh`:** Every module directory under `lib/` (including nested sub-modules such as `lib/audio/ctrl/` and `lib/audio/host/`) must contain a module metadata file (usually `.module.bash`) declaring `# @file <module>/.module.bash`, `# @version X.Y.Z`, `# @brief`, `# @description`, and matching `[[ -v <MODULE>_VERSION ]] || readonly <MODULE>_VERSION="X.Y.Z"`.
* **Automated Enforcement (`bin/check-libsh`):** `check_versions` subcommand of `bin/check-libsh` must verify that every directory under `lib/` containing `.bash`/`.sh` files (excluding `.git` and `old`) ships a `.module.sh` file so `libsh status <mod>` and `libsh doc <mod>` always resolve module metadata.

---

## 10. General coding niceties

* **Step-Header Comments in Multi-Step Functions:** Whenever a function body contains more than one distinct logical step (for example: argument validation, state lookup, value scaling, hardware/OSC dispatch, and state persistence), prefix each step's code block with a concise `# <Step summary>` comment. Clear step headers make control flow scannable and make future insertions or edits unambiguous.
* **Numbered Test Groups (`# Test 1. ...`) & Sub-Assertions (`1a.`, `1b.`):** Prefix every logical test section header in `tests/test_*.bash` with `# Test <N>. <Title>` so sections are immediately searchable, and label every assertion inside that group sequentially (`1a. ...`, `1b. ...`, `2a. ...`) so test failures pinpoint the exact section and check at a glance.

---

## 11. Protocol, Config & IPC Versioning (Boundary Defense-in-Depth)

* **Every Protocol & Schema Carries a Version:** Every YAML schema (`types.yml`, `defaults.yml`, `driver.yml`, user `config.yml`), compiled cache (`config.compiled.bash`), runtime state file (`state.env`), and IPC/worker wire stream (`fob-bridge.py`, `$FOB_CMD_FIFO`) must declare an explicit `schema_version` / `protocol_version`.
* **Validate at Startup & Handshake Boundaries, Not Hot Paths:**
  * Workers emit `INIT <protocol_version>` on startup; `bin/fob` logs active config and protocol versions at startup (`msg_info` / `msg_debug`) and detects stale/incompatible `state.env` or `config.compiled.bash` versions cleanly (supporting `--clear-state` or automatic migration/reset).
  * Hot-path functions (such as `ctrl_fp_norm_to_fader_hex`, `ctrl_fp_parse`, `scale_to_norm`) assume validated canonical integers (`0..1000000`) and stay pure arithmetic without defensive regex guards.
