# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file shm/.module.bash
# @version 0.1.0
# @brief Shared-memory and low-latency state persistence helpers.
# @description Atomic file and `/dev/shm` state read/write primitives (`shm/state`).

[[ -v SHM_VERSION ]] || readonly SHM_VERSION="0.1.0"
