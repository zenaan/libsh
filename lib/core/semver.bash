# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/semver.bash
# @version 0.1.0
# @brief Version comparison and validation helpers (`sort -V` / semver semantics).
# @description
#   Provides predicates (`semver_lt`, `semver_le`, `semver_gt`, `semver_ge`,
#   `semver_eq`), three-way comparison (`semver_cmp`), and version format validation
#   (`semver_is_valid`) for dotted version strings and pre-release tags.

libsh guard && return 0
[[ -v CORE_SEMVER_VERSION ]] || readonly CORE_SEMVER_VERSION="0.1.0"

# @description Return 0 if `<ver>` is a non-empty dotted version string (with optional `v` prefix or `-pre`/`+build` suffix).
#
# @example
#   semver_is_valid "0.4.11" && echo "valid"
#
# @arg $1 string Version string to validate.
# @exitcode 0 Valid version string.
# @exitcode 1 Empty or malformed version string.
semver_is_valid() {
	local v="${1:-}"
	[[ "$v" =~ ^v?[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]]
}

# @description Return 0 if `$1 == $2` (ignoring optional leading `v` prefix).
# @arg $1 string First version string.
# @arg $2 string Second version string.
# @exitcode 0 Versions are equal.
# @exitcode 1 Versions differ.
semver_eq() {
	local a="${1#v}" b="${2#v}"
	[[ -n "$a" && "$a" == "$b" ]]
}

# @description Return 0 if `$1 < $2` according to natural version sort (`sort -V`).
# @arg $1 string First version string.
# @arg $2 string Second version string.
# @exitcode 0 `$1` is strictly less than `$2`.
# @exitcode 1 `$1` is greater than or equal to `$2`.
semver_lt() {
	local a="${1#v}" b="${2#v}"
	[[ -n "$a" && -n "$b" && "$a" != "$b" ]] || return 1
	[[ "$(printf '%s\n%s\n' "$a" "$b" | LC_ALL=C sort -V | head -n1)" == "$a" ]]
}

# @description Return 0 if `$1 <= $2`.
# @arg $1 string First version string.
# @arg $2 string Second version string.
# @exitcode 0 `$1` is less than or equal to `$2`.
# @exitcode 1 `$1` is strictly greater than `$2`.
semver_le() {
	semver_eq "$1" "$2" || semver_lt "$1" "$2"
}

# @description Return 0 if `$1 > $2` according to natural version sort (`sort -V`).
# @arg $1 string First version string.
# @arg $2 string Second version string.
# @exitcode 0 `$1` is strictly greater than `$2`.
# @exitcode 1 `$1` is less than or equal to `$2`.
semver_gt() {
	local a="${1#v}" b="${2#v}"
	[[ -n "$a" && -n "$b" && "$a" != "$b" ]] || return 1
	[[ "$(printf '%s\n%s\n' "$a" "$b" | LC_ALL=C sort -V | tail -n1)" == "$a" ]]
}

# @description Return 0 if `$1 >= $2`.
# @arg $1 string First version string.
# @arg $2 string Second version string.
# @exitcode 0 `$1` is greater than or equal to `$2`.
# @exitcode 1 `$1` is strictly less than `$2`.
semver_ge() {
	semver_eq "$1" "$2" || semver_gt "$1" "$2"
}

# @description Three-way version comparison populating `<out_var>` with `-1` (`$2 < $3`), `0` (`$2 == $3`), or `1` (`$2 > $3`).
#
# @example
#   semver_cmp cmp "0.4.10" "0.4.11"   # cmp=-1
#
# @arg $1 string Name of caller variable (`local -n`) to receive `-1`, `0`, or `1`.
# @arg $2 string First version string.
# @arg $3 string Second version string.
# @exitcode 0 Comparison completed.
semver_cmp() {
	local -n _core_semver_cmp_out="$1"
	local _csc_a="${2:-}" _csc_b="${3:-}"
	if semver_eq "$_csc_a" "$_csc_b"; then
		_core_semver_cmp_out=0
	elif semver_lt "$_csc_a" "$_csc_b"; then
		_core_semver_cmp_out=-1
	else
		_core_semver_cmp_out=1
	fi
}
