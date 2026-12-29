# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file bin/_shellcheck_helpers.bash
# @version 0.1.0
# @brief Shared shell script discovery helper for `bin/check-libsh` and `bin/shellcheck`.

[[ -v _SHELLCHECK_HELPERS_VERSION ]] || readonly _SHELLCHECK_HELPERS_VERSION="0.1.0"

collect_shellcheck_files() {
	local -n _bin_shellcheck_helpers_collect_out="$1"
	local root_dir="${2:-$LIBSH_HOME}"
	shift 2 || true

	local -a scan_targets=()
	local raw="" resolved=""
	if (( $# == 0 )); then
		scan_targets=("$root_dir")
	else
		local missing=0
		for raw in "$@"; do
			if [[ ! -e "$raw" ]]; then
				printf 'ERROR: Path not found: %s\n' "$raw" >&2
				missing=1
				continue
			fi
			resolved="$(command readlink -f -- "$raw")"
			scan_targets+=("$resolved")
		done
		(( missing )) && return 1
	fi

	if declare -F vcs_filter_ignored >/dev/null 2>&1; then
		mapfile -d '' -t _bin_shellcheck_helpers_collect_out < <(
			command find "${scan_targets[@]}" \
				\( -name '.git' -o -name 'old' \) -prune -o \
				-type f \
				! \( -name '*.yml' -o -name '*.yaml' -o -name '*.py' -o -name '*.md' -o -name '*.json' \) \
				\( \
					-name '*.bash' -o \
					-name '*.sh' -o \
					-path '*/etc/*' -o \
					\( \( -path '*/bin/*' -o -path '*/tests/*' \) -perm /111 \) \
				\) -print0 | LC_ALL=C command sort -z | vcs_filter_ignored "$LIBSH_HOME" "$root_dir"
		)
	else
		mapfile -d '' -t _bin_shellcheck_helpers_collect_out < <(
			command find "${scan_targets[@]}" \
				\( -name '.git' -o -name 'old' \) -prune -o \
				-type f \
				! \( -name '*.yml' -o -name '*.yaml' -o -name '*.py' -o -name '*.md' -o -name '*.json' \) \
				\( \
					-name '*.bash' -o \
					-name '*.sh' -o \
					-path '*/etc/*' -o \
					\( \( -path '*/bin/*' -o -path '*/tests/*' \) -perm /111 \) \
				\) -print0 | LC_ALL=C command sort -z
		)
	fi
}
