# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file vcs/.module.bash
# @version 0.1.0
# @brief Version control system helpers and ignore-filter utilities.
# @description Git and VCS integration libraries such as `.gitignore` stream filtering (`vcs/ignore`).

[[ -v VCS_VERSION ]] || readonly VCS_VERSION="0.1.0"
