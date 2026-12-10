# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH core/env - resolve canonical entry-script path, directory, and name
#
# Exports/sets readonly:
#  - SCRIPT_PATH  Canonical physical path of the entry script
#  - SCRIPT_DIR   Canonical directory containing the entry script
#  - SCRIPT_NAME  Basename of the entry script (useful for usage/error messages)
#  - RUNTIME_DIR  $XDG_RUNTIME_DIR if writable, otherwise /dev/shm

libsh guard && return 0

_env_entry="${BASH_SOURCE[-1]:-$0}"
_env_resolved=""

if _libsh_resolve_path _env_resolved "$_env_entry" 2>/dev/null; then
	[[ -v SCRIPT_PATH ]] || readonly SCRIPT_PATH="$_env_resolved"
	[[ -v SCRIPT_DIR ]]  || readonly SCRIPT_DIR="${_env_resolved%/*}"
	[[ -v SCRIPT_NAME ]] || readonly SCRIPT_NAME="${_env_resolved##*/}"
fi

if [[ -n "${XDG_RUNTIME_DIR:-}" && -w "${XDG_RUNTIME_DIR}" ]]; then
	[[ -v RUNTIME_DIR ]] || readonly RUNTIME_DIR="$XDG_RUNTIME_DIR"
else
	[[ -v RUNTIME_DIR ]] || readonly RUNTIME_DIR="/dev/shm"
fi

unset _env_entry _env_resolved
