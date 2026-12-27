# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file core/.module.sh
# @version 0.1.0
# @brief Core runtime primitives for messaging, traps, and configuration loading.
# @description Universal foundational libraries for structured diagnostic output (`core/msg`),
#   LIFO exit and signal trap chaining (`core/trap`), and layered YAML configuration (`core/yaml`).

[[ -v CORE_VERSION ]] || readonly CORE_VERSION="0.1.0"
