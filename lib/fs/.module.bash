# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file fs/.module.bash
# @version 0.1.0
# @brief Filesystem path canonicalization, inspection, and traversal utilities.
# @description Zero-subshell-on-fast-path helpers for canonical path resolution,
#   component splitting, upward project-root discovery, and containment checks (`fs/path`).

[[ -v FS_VERSION ]] || readonly FS_VERSION="0.1.0"
