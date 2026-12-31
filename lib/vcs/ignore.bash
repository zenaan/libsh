# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/vcs/ignore.bash
# @version 0.1.0
# @brief Filter file path streams using active Version Control System ignore rules.
# @description
#   Filters NUL-delimited file paths on standard input against the ignore rules
#   (such as `.gitignore`) of a target VCS repository root, passing through
#   all paths unchanged when no supported VCS repository is detected.
#
#   Currently supports Git repositories (falling back to pass-through outside Git).

libsh guard && return 0
[[ -v VCS_IGNORE_VERSION ]] || readonly VCS_IGNORE_VERSION="0.1.0"

# @description Filter NUL-delimited paths on stdin, omitting paths ignored by the VCS at `<repo_dir>`.
#   Accepts absolute paths under `[base_dir]` or repository-relative paths (e.g. `lib/foo.bash`
#   or `./lib/foo.bash`) and preserves the original input path format on stdout.
#
# @example
#   find "$root_dir" -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT" "$root_dir"
#   find lib -type f -print0 | sort -z | vcs_filter_ignored "$REPO_ROOT"
#
# @arg $1 string Path to the VCS repository root (e.g. `$LIBSH_HOME`).
# @arg $2 string Optional path prefix to strip before querying VCS ignore rules (defaults to `$1`).
#
# @stdin NUL-delimited list of file paths.
# @stdout NUL-delimited list of non-ignored file paths (preserving original formatting).
# @exitcode 0 Filtering completed successfully.
vcs_filter_ignored() {
	local repo_dir="$1"
	local base_dir="${2:-$1}"
	repo_dir="${repo_dir%/}"
	base_dir="${base_dir%/}"

	if git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		local -A ignored=()
		local -a orig_paths=()
		local -a rel_paths=()
		local raw="" rel="" i=0

		while IFS= read -r -d '' raw; do
			orig_paths+=("$raw")
			rel="$raw"
			if [[ -n "$base_dir" && "$base_dir" != "." && "$rel" == "${base_dir}/"* ]]; then
				rel="${rel#"${base_dir}/"}"
			else
				rel="${rel#./}"
			fi
			rel_paths+=("$rel")
		done

		(( ${#orig_paths[@]} == 0 )) && return 0

		while IFS= read -r -d '' rel; do
			ignored["$rel"]=1
		done < <(unset GIT_DIR GIT_WORK_TREE; printf '%s\0' "${rel_paths[@]}" | git -C "$repo_dir" check-ignore --stdin -z 2>/dev/null || true)

		for (( i = 0; i < ${#orig_paths[@]}; i++ )); do
			rel="${rel_paths[$i]}"
			[[ -n "${ignored[$rel]+x}" ]] || printf '%s\0' "${orig_paths[$i]}"
		done
		return 0
	fi

	# Fallback when not inside a recognized VCS repository: pass stream through unchanged
	cat
}
