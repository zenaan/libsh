<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# Local Checks, CI Workflow & Versioning Guide

This guide covers how to run pre-commit and staging checks locally, how automated GitHub Actions CI works, and how to tag and release new versions of **LibSH** and **`libsh-env`**.

---

## 1. Pre-Commit Local Checks

Before committing or pushing changes, run `./bin/check-libsh` from the repository root:

```bash
# Run the full verification pipeline (tests, shdoc freshness, ShellCheck, SPDX REUSE)
./bin/check-libsh --strict

# Pre-commit / staged-index mode: verifies ONLY staged Git index contents
./bin/check-libsh --staged --strict
```

### Optional: Run Individual Stages Only
* **Unit & integration tests only:** `./bin/check-libsh test` (or pass test targets directly: `./bin/check-libsh tests/test_libsh-env.bash` / `./bin/check-libsh test_libsh-env.bash`)
* **Documentation freshness only:** `./bin/check-libsh docs`
* **Static lint only:** `./bin/check-libsh lint` (or `./bin/check-libsh lint bin/fob lib/core/msg.bash`)
* **SPDX license audit only:** `./bin/check-libsh reuse`
* **Version consistency audit only:** `./bin/check-libsh versions` (verifies every module `.module.bash` (and/or `.module.sh`) and public library declares `# @version` / `<TARGET>_VERSION` and that all dual declarations match)
* **Version consistency audit only:** `./bin/check-libsh versions` (verifies every module directory under `lib/` ships `.module.bash` and/or `.module.sh` metadata, validates `# @version` / `<TARGET>_VERSION` semver syntax via `core/semver`, and enforces matching dual declarations)

> **Note:** Both `bin/check-libsh` and `bin/gen-docs-libsh` automatically filter candidate paths through `lib/vcs/ignore.bash` (`vcs_filter_ignored`), so editor swap files (`*.swp`), backups (`*~`), and `.gitignore`d artifacts are never scanned.

---

## 2. Automated GitHub Actions CI

Every push to `main` and every pull request automatically triggers `.github/workflows/ci.yml` on `ubuntu-latest` (using `actions/checkout` with `fetch-depth: 0` so commit-range checks can inspect `HEAD~1` and `origin/$GITHUB_BASE_REF`):

1. **REUSE Compliance Check:** Runs `fsfe/reuse-action` to confirm every tracked file has valid SPDX headers or `REUSE.toml` coverage.
2. **Tool Setup (`shdoc`):** Builds and caches `reconquest/shdoc` (`v1.4`).
3. **Lint, Docs Freshness & Test Suite:** Runs `./bin/check-libsh --strict --skip-reuse`, executing:
   * All `tests/test_*.bash` suites.
   * `bin/gen-docs-libsh check` to verify `docs/reference.md` and `docs/cli-apps.md` match `shdoc` output.
   * `check_libsh_env_version` to emit a GitHub `::warning` annotation if `bin/libsh-env` changed without bumping `LIBSH_ENV_VERSION`.
   * `bin/shellcheck` across all `.bash`, `.sh`, `bin/*`, `etc/*`, and `tests/*` files.

### Viewing CI Results
* Open the **Actions** tab on GitHub to inspect build logs and warning annotations.
* Failed steps expand automatically to show the exact ShellCheck warning, stale documentation diff, or failing test assertion.

---

## 3. Adding New Modules or Tests

* **New module directories (`lib/<modname>/.module.bash`):**
  * Place a `.module.bash` metadata file inside each module directory (`lib/<modname>/.module.bash`) starting with the two `# SPDX-*` comment lines, `shdoc` annotations (`# @file <modname>/.module.bash`, `# @version 0.1.0`, `# @brief`, `# @description`), and `[[ -v <MOD>_VERSION ]] || readonly <MOD>_VERSION="0.1.0"`. (If adding a POSIX-compliant library in any module, add a corresponding `.module.sh` metadata file to that module.)
  * Because `.module.bash` is dot-prefixed, `libsh source` skips it when loading module directories, while `libsh doc`, `libsh status`, `libsh search -d`, `libsh version`, and `bin/gen-docs-libsh` use it for module-level version and summary metadata.
* **New libraries (`lib/<modname>/<library>.bash`):**
  * Start with the two `# SPDX-*` comment lines, `shdoc` annotations (`# @file`, `# @version 0.1.0`, `# @brief`, `# @description`), `libsh guard && return 0`, and `[[ -v <LIB>_VERSION ]] || readonly <LIB>_VERSION="0.1.0"`.
  * Keep the library strict-mode (`set -euo pipefail`) and `libsh reload` friendly (guard `readonly` variables with `[[ -v VAR ]] || readonly VAR=...`).
  * Remember: always pass `-g` for library-level (global) arrays and associative arrays (`declare -ga my_list=(...)`, `declare -gA my_map=(...)`). Plain assignments (`FOO=1`, `readonly BAR=2`) bind globally automatically.
* **New test suites (`tests/test_<name>.bash`):**
  * Name library suites `tests/test_<modname>-<library>.bash` (matching `lib/<modname>/<library>.bash`) and make the file executable (`chmod +x tests/test_<name>.bash`).
  * `./bin/check-libsh` automatically discovers and executes any `tests/test_*.bash` file.
* **New dotfiles or non-code assets:**
  * Add inline `# SPDX-*` headers where supported, or register the path in `REUSE.toml`.

### Version Metadata Policy (`bin/check-libsh versions`)

| File Category | Version Requirement | Consistency Rule |
| :--- | :--- | :--- |
| **Core & Modules** (`libsh.bash`, `lib/**/.module.bash`) | **Required** (`# @version` and/or `<MOD>_VERSION`) | If both are present, they **must match** (`check-libsh` fails on missing or mismatching versions). |
| **Public Libraries** (`lib/**/*.bash`, `lib/**/*.sh`, excluding `_*`) | **Required** (`# @version` and/or `<LIB>_VERSION`) | If both are present, they **must match** (`check-libsh` fails on missing or mismatching versions). |
| **Private Helpers & Assets** (`lib/**/_*.bash`, `lib/**/_*.sh`, `lib/**` non-shell files, `bin/*`) | **Optional** | If both `# @version` and `<TARGET>_VERSION` are present, they **must match** (`check-libsh` fails on mismatch). |

---

## 4. Versioning & Tagging Releases

LibSH maintains **independent annotated tag streams** so the core loader, environment manager, developer tools, and audio utilities can evolve and be released at their own pace:

| Component | Target File | Tag Prefix | Example |
| :--- | :--- | :--- | :--- |
| **Core LibSH** (`libsh.bash` & `lib/`) | `libsh.bash` (`LIBSH_VERSION`) | `vX.Y.Z` | `v0.5.2` |
| **Environment Manager** | `bin/libsh-env` (`LIBSH_ENV_VERSION`) | `libsh-env-vX.Y.Z` | `libsh-env-v0.6.11` |
| **FaderPort Bridge** | `bin/fob` (`FOB_VERSION`) | `fob-vX.Y.Z` | `fob-v0.4.0` |
| **Audio CLI** | `bin/zudio` (`ZUDIO_VERSION`) | `zudio-vX.Y.Z` | `zudio-v0.3.0` |
| **ShellCheck Wrapper** | `bin/shellcheck` (`SHELLCHECK_WRAPPER_VERSION`) | `shellcheck-vX.Y.Z` | `shellcheck-v0.1.0` |
| **Docs & Bump Tool** | `bin/gen-docs-libsh` (`GEN_DOCS_VERSION`) | `gen-docs-libsh-vX.Y.Z` | `gen-docs-libsh-v0.2.0` |
| **Verification Runner** | `bin/check-libsh` (`CHECK_LIBSH_VERSION`) | `check-libsh-vX.Y.Z` | `check-libsh-v0.2.0` |

### Unified Release Workflow (`./bin/gen-docs-libsh bump`)
1. Bump the component's version constant, `# @version` header, matching `EXPECTED_*_VERSION` test constant, `README.md` version pill bar, and `docs/*.md` reference docs in one command (where `<component>` is `libsh`, `libsh-env`, `fob`, `zudio`, `shellcheck`, `gen-docs-libsh`, `check-libsh`, or any `lib/...` library or module path):

```bash
./bin/gen-docs-libsh bump <component> X.Y.Z
```

2. Review `git diff` and commit (your `pre-commit` hook runs `./bin/check-libsh --staged --strict --fail-if-dirty` automatically):

```bash
git commit -am "chore(release): bump <component> to vX.Y.Z"
```

3. Create an annotated tag using the component's tag prefix and push:

```bash
git tag -a <tag-prefix>X.Y.Z -m "Release <component> X.Y.Z"
git push origin main --follow-tags
```

---

## 5. Commit Message Convention (Conventional Commits)

LibSH follows the [Conventional Commits](https://conventionalcommits.org) specification:

```text
<type>(<optional scope[,scope...]>)[!]: <short imperative summary>
```

### Standard Types (`<type>`)

| Type | Description | Examples in LibSH |
| :--- | :--- | :--- |
| **`feat`** | New feature or user-facing capability | New subcommand, CLI option, library helper |
| **`fix`** | Bug fix | Path resolution edge case, ShellCheck warning fix |
| **`docs`** | Documentation-only changes | `README.md`, `docs/*.md`, inline `shdoc` blocks |
| **`refactor`** | Code restructuring without behavior change | Splitting drivers, internal helper cleanup |
| **`test`** | Adding or updating tests | `tests/test_libsh.bash`, `tests/test_libsh-env.bash` |
| **`chore`** | Maintenance, tooling, or release bumps | `chore(release): bump LibSH version to vX.Y.Z`, hooks |
| **`ci`** | CI/CD workflow or verification runner changes | `.github/workflows/ci.yml`, `bin/check-libsh` |
| **`perf`** | Performance improvements | Eliminating subshell forks or hot-loop overhead |
| **`style`** | Formatting or whitespace-only changes | Indentation, quote normalization |
| **`build`** | Packaging, installation, or dependency changes | Prefix layout, install/uninstall mechanics |
| **`revert`** | Reverting a previous commit | Rolling back an earlier commit |

* **Common Scopes:** `core`, `env`, `audio`, `fob`, `zudio`, `completions`, `lint`, `check`, `docs`, `tests`, `release` (comma-separated when spanning multiple areas, e.g., `feat(core,completions,tests,docs): ...`).
* **Breaking Changes:** Append `!` before the colon (e.g., `feat(core)!: ...`) and explain migration steps in the commit body.
