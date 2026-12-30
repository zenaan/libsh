# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/vcs/git.bash
# @version 0.1.0
# @brief Git repository root discovery and version describe suffix formatting.
# @description
#   Provides Git working-tree root resolution (`vcs_git_root`) and clean
#   `+<commits>-g<sha>[-dirty]` version suffix formatting (`vcs_git_describe_suffix`).

libsh guard && return 0
[[ -v VCS_GIT_VERSION ]] || readonly VCS_GIT_VERSION="0.1.0"

# @description Populate `<out_var>` with the canonical top-level Git repository root containing `[dir]`.
# Hardened against inherited `GIT_DIR`/`GIT_WORK_TREE`.
#
# @example
#   vcs_git_root repo_root "$PWD"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the repository root path.
# @arg $2 string Directory inside the repository (defaults to `$PWD`).
# @exitcode 0 Repository root resolved.
# @exitcode 1 Directory is not inside a Git work tree.
vcs_git_root() {
	local -n _vcs_git_root_out="$1"
	local _vg_dir="${2:-$PWD}"
	local _vg_root=""
	_vg_root="$(unset GIT_DIR GIT_WORK_TREE; git -C "$_vg_dir" rev-parse --show-toplevel 2>/dev/null)" || return 1
	[[ "$_vg_root" == -* ]] && _vg_root="./$_vg_root"
	_vcs_git_root_out="$(unset CDPATH; builtin cd -P "$_vg_root" 2>/dev/null && printf '%s' "$PWD")" || return 1
}

# @description Populate `<out_var>` with `+<commits>-g<sha>[-dirty]` (or `-dirty` / `+g<sha>[-dirty]`) for `<dir>`.
#
# @example
#   vcs_git_describe_suffix suffix "$LIBSH_HOME" "v*"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the suffix string (empty if clean on tag or not Git).
# @arg $2 string Directory inside the Git repository.
# @arg $3 string Tag glob pattern passed to `git describe --match` (defaults to `*`).
# @exitcode 0 Always succeeds.
vcs_git_describe_suffix() {
	local -n _vcs_git_describe_suffix_out="$1"
	local _vg_dir="${2:-}" _vg_tag_glob="${3:-*}"
	_vcs_git_describe_suffix_out=""
	[[ -d "$_vg_dir" ]] || return 0

	local _vg_desc="" _vg_count="" _vg_rest="" _vg_dirty=""
	if _vg_desc="$(unset GIT_DIR GIT_WORK_TREE; git -C "$_vg_dir" describe --tags --match "$_vg_tag_glob" --long --dirty 2>/dev/null)"; then
		if [[ "$_vg_desc" == *-dirty ]]; then
			_vg_dirty="-dirty"
			_vg_desc="${_vg_desc%-dirty}"
		fi
		_vg_rest="${_vg_desc##*-g}"
		_vg_desc="${_vg_desc%-g*}"
		_vg_count="${_vg_desc##*-}"
		if [[ "$_vg_count" =~ ^[0-9]+$ ]] && (( _vg_count > 0 )); then
			_vcs_git_describe_suffix_out="+${_vg_count}-g${_vg_rest}${_vg_dirty}"
		elif [[ -n "$_vg_dirty" ]]; then
			_vcs_git_describe_suffix_out="$_vg_dirty"
		fi
	elif _vg_desc="$(unset GIT_DIR GIT_WORK_TREE; git -C "$_vg_dir" rev-parse --short HEAD 2>/dev/null)"; then
		[[ -n "$(unset GIT_DIR GIT_WORK_TREE; git -C "$_vg_dir" status --porcelain 2>/dev/null)" ]] && _vg_dirty="-dirty"
		_vcs_git_describe_suffix_out="+g${_vg_desc}${_vg_dirty}"
	fi
	return 0
}
