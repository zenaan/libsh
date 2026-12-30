# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file core/.module.bash
# @version 0.1.0
# @brief Core runtime primitives for messaging, traps, locking, events, versioning, and configuration.
# @description Universal foundational libraries for structured diagnostic output (`core/msg`),
#   LIFO exit and signal trap chaining (`core/trap`), single-instance advisory locks (`core/lock`),
#   kernel-scheduled multiplexed event loops (`core/event`), semantic version comparison (`core/semver`),
#   and layered YAML configuration (`core/yaml`).

[[ -v CORE_VERSION ]] || readonly CORE_VERSION="0.1.0"
