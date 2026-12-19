<!--
SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT
-->

# Local Checks, CI Workflow & Versioning Guide

This guide covers how to run pre-commit checks locally, how automated GitHub Actions CI works, and how to release new versions of **LibSH**.

---

## 1. Pre-Commit Local Checks

Before pushing commits or opening a pull request, run both verification tools from the repository root:

```bash
# 1. Run ShellCheck static analysis and all isolated test suites
./bin/check-libsh

# 2. Verify SPDX copyright & triple-license compliance across all files
reuse lint
```

### Optional: Run Specific Checks Only
* **Static lint only:** `./bin/check-libsh --lint-only`
* **Single file lint:** `./bin/check-libsh libsh.bash`
* **Single test suite:** `./tests/test_circular.bash`

---

## 2. Automated GitHub Actions CI

Every push to `main` and every pull request automatically triggers `.github/workflows/ci.yml` on `ubuntu-latest`. The workflow executes three stages:

1. **Tool Setup:** Installs `shellcheck` and `reuse` (via `pipx`).
2. **License Audit:** Runs `reuse lint` to confirm every new or modified file has valid SPDX headers or `REUSE.toml` coverage.
3. **Lint & Test Runner:** Runs `./bin/check-libsh` to lint all `.bash`, `.sh`, `bin/*`, `etc/*`, and `tests/*` scripts and execute every `tests/test_*.bash` suite.

### Viewing CI Results
* Open the **Actions** tab on GitHub (`https://github.com`) to inspect build logs.
* Failed steps expand automatically to show the exact ShellCheck warning, REUSE file gap, or failing assertion line.

---

## 3. Adding New Modules or Tests

* **New library modules (`lib/<domain>/<name>.bash`):**
  * Start with the two SPDX comment lines followed by `libsh guard && return 0`.
  * Keep the module strict-mode (`set -euo pipefail`) and `libsh reload` friendly (guard `readonly` variables with `[[ -v VAR ]] || readonly VAR=...`).
* **New test suites (`tests/test_<name>.bash`):**
  * Make the file executable (`chmod +x tests/test_<name>.bash`).
  * `./bin/check-libsh` automatically discovers and executes any `tests/test_*.bash` file.
* **New dotfiles or non-code assets:**
  * Add the file path to `REUSE.toml` if it cannot hold inline `# SPDX-*` comments.

---

## 4. Versioning & Tagging Releases

1. Update `readonly LIBSH_VERSION="X.Y.Z"` near the top of `libsh.bash`.
2. Run `./bin/check-libsh && reuse lint` locally.
3. Commit and tag the release using annotated tags:
   ```bash
   git add libsh.bash                                      # ACTUALLY bump the version :)
   git commit -m "chore(release): bump version to vX.Y.Z"  # use this message (separate version bumps from features, fixes etc)
   #git tag -a vX.Y.Z -m "LibSH vX.Y.Z ..."                # use this for minor releases or quick fix point releases
   git tag -a vX.Y.0                                       # draft a decent summary
   git push origin main --tags                             # set it free
   ```

