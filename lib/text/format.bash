# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/text/format.bash
# @version 0.1.0
# @brief Human-readable byte and text formatting helpers.
# @description
#   Provides lightweight pure-Bash formatting utilities (such as `format_bytes`)
#   with zero external forks.

libsh guard && return 0
[[ -v TEXT_FORMAT_VERSION ]] || readonly TEXT_FORMAT_VERSION="0.1.0"


# @description Format a byte count into a human-readable binary unit string (`B`, `K`, `M`, `G`, `T`, `P`).
#
# @example
#   format_bytes 1536        # -> 1K
#   format_bytes 1073741824  # -> 1G
#
# @arg $1 int Non-negative integer size in bytes.
#
# @stdout Formatted size string (integer value with unit suffix).
# @exitcode 0 Always succeeds.
format_bytes() {
    local bytes=$1
    local suffixes=('B' 'K' 'M' 'G' 'T' 'P')
    local i=0

    # Scale down by 1024 until the value fits neatly
    while (( bytes >= 1024 && i < 5 )); do
        (( bytes /= 1024 ))
        (( i++ ))
    done

    echo "${bytes}${suffixes[$i]}"
}

