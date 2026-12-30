# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/fs/path.bash
# @version 0.1.0
# @brief Zero-subshell-on-fast-path canonical path resolution and filesystem path helpers.
# @description
#   Provides hostile-shell-safe (`CDPATH`, leading `-*`, symlinks) path canonicalization
#   (`path_resolve`), pure-Bash component extraction (`path_dir`, `path_base`,
#   `path_ext`, `path_stem`, `path_join`), upward marker traversal (`path_walk_up`),
#   and directory containment predicates (`path_is_within`).

libsh guard && return 0
[[ -v FS_PATH_VERSION ]] || readonly FS_PATH_VERSION="0.1.0"

# @description Populate `<out_var>` with the canonical physical path of `<path>`,
#   resolving symlinks, `.`/`..` segments, and leading `-*` names safely.
#   Executes with zero forks when `<path>` is already an un-symlinked canonical path.
#
# @example
#   path_resolve canon_file "./../lib/../lib/core/msg.bash"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the canonical path.
# @arg $2 string File or directory path to resolve.
# @exitcode 0 Path resolved into `<out_var>`.
# @exitcode 1 Empty path or parent directory cannot be resolved.
path_resolve() {
	local -n _fs_path_resolve_out="$1"
	local _fp_src="${2:-}" _fp_dir="" _fp_base=""
	[[ -n "$_fp_src" ]] || return 1

	if [[ -L "$_fp_src" ]]; then
		_fp_src="$(command readlink -f -- "$_fp_src")" || return 1
	fi

	if [[ "$_fp_src" == */* ]]; then
		_fp_dir="${_fp_src%/*}"
		_fp_dir="${_fp_dir:-/}"
		_fp_base="${_fp_src##*/}"
	else
		_fp_dir="$PWD"
		_fp_base="$_fp_src"
	fi

	if [[ "$_fp_dir" != /* || "$_fp_dir" == *..* || "$_fp_dir" == *./* || -L "$_fp_dir" ]]; then
		[[ "$_fp_dir" == -* ]] && _fp_dir="./$_fp_dir"
		_fp_dir="$(builtin unset CDPATH; builtin cd -P "$_fp_dir" 2>/dev/null && builtin printf '%s' "$PWD")" || return 1
	fi

	if [[ -z "$_fp_base" || "$_fp_base" == "." ]]; then
		_fs_path_resolve_out="$_fp_dir"
	elif [[ "$_fp_base" == ".." ]]; then
		[[ "$_fp_dir" == -* ]] && _fp_dir="./$_fp_dir"
		_fs_path_resolve_out="$(builtin unset CDPATH; builtin cd -P "$_fp_dir/.." 2>/dev/null && builtin printf '%s' "$PWD")" || return 1
	elif [[ "$_fp_dir" == "/" ]]; then
		_fs_path_resolve_out="/${_fp_base}"
	else
		_fs_path_resolve_out="${_fp_dir}/${_fp_base}"
	fi
}

# @description Populate `<out_var>` with the directory portion of `<path>` (pure-Bash `dirname`).
#
# @example
#   path_dir parent "/usr/local/bin/fob"   # parent="/usr/local/bin"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the directory path.
# @arg $2 string Input path.
# @exitcode 0 Always succeeds.
path_dir() {
	local -n _fs_path_dir_out="$1"
	local _fp_p="${2:-}"
	if [[ -z "$_fp_p" || "$_fp_p" == "." ]]; then
		_fs_path_dir_out="."
		return 0
	fi
	while [[ "$_fp_p" != "/" && "$_fp_p" == */ ]]; do
		_fp_p="${_fp_p%/}"
	done
	if [[ "$_fp_p" == "/" ]]; then
		_fs_path_dir_out="/"
	elif [[ "$_fp_p" != */* ]]; then
		_fs_path_dir_out="."
	else
		_fp_p="${_fp_p%/*}"
		_fs_path_dir_out="${_fp_p:-/}"
	fi
}

# @description Populate `<out_var>` with the final filename component of `<path>` (pure-Bash `basename`).
#
# @example
#   path_base name "/usr/local/bin/fob/"   # name="fob"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the basename.
# @arg $2 string Input path.
# @exitcode 0 Always succeeds.
path_base() {
	local -n _fs_path_base_out="$1"
	local _fp_p="${2:-}"
	if [[ -z "$_fp_p" ]]; then
		_fs_path_base_out=""
		return 0
	fi
	while [[ "$_fp_p" != "/" && "$_fp_p" == */ ]]; do
		_fp_p="${_fp_p%/}"
	done
	if [[ "$_fp_p" == "/" ]]; then
		_fs_path_base_out="/"
	else
		_fs_path_base_out="${_fp_p##*/}"
	fi
}

# @description Populate `<out_var>` with the file extension including leading dot (e.g. `.bash`),
#   or empty string for extensionless files and dotfiles (e.g. `.bashrc`, `Makefile`).
#
# @example
#   path_ext ext "lib/core/msg.bash"   # ext=".bash"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the extension.
# @arg $2 string Input path.
# @exitcode 0 Always succeeds.
path_ext() {
	local -n _fs_path_ext_out="$1"
	local _fp_b=""
	path_base _fp_b "${2:-}"
	if [[ "$_fp_b" == *.* && "$_fp_b" != .* && "$_fp_b" != *. ]]; then
		_fs_path_ext_out=".${_fp_b##*.}"
	else
		_fs_path_ext_out=""
	fi
}

# @description Populate `<out_var>` with the basename of `<path>` without its final extension.
#
# @example
#   path_stem stem "lib/core/msg.bash"   # stem="msg"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the stem.
# @arg $2 string Input path.
# @exitcode 0 Always succeeds.
path_stem() {
	local -n _fs_path_stem_out="$1"
	local _fp_b="" _fp_ext=""
	path_base _fp_b "${2:-}"
	path_ext _fp_ext "$_fp_b"
	_fs_path_stem_out="${_fp_b%"$_fp_ext"}"
}

# @description Safely join `<base>` and one or more `<segment>` arguments into `<out_var>`
#   without duplicate `/` separators (resets to `<segment>` if a segment starts with `/`).
#
# @example
#   path_join full "/usr/local/" "share/libsh/" "libsh.bash"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the joined path.
# @arg $2 string Base path.
# @arg $@ string Additional path segments.
# @exitcode 0 Always succeeds.
path_join() {
	local -n _fs_path_join_out="$1"
	local _fp_acc="${2:-}"
	shift 2 || { _fs_path_join_out="$_fp_acc"; return 0; }

	local _fp_seg=""
	for _fp_seg in "$@"; do
		[[ -z "$_fp_seg" ]] && continue
		if [[ "$_fp_seg" == /* || -z "$_fp_acc" ]]; then
			_fp_acc="$_fp_seg"
		else
			while [[ "$_fp_acc" != "/" && "$_fp_acc" == */ ]]; do
				_fp_acc="${_fp_acc%/}"
			done
			while [[ "$_fp_seg" == /* ]]; do
				_fp_seg="${_fp_seg#/}"
			done
			if [[ "$_fp_acc" == "/" ]]; then
				_fp_acc="/${_fp_seg}"
			else
				_fp_acc="${_fp_acc}/${_fp_seg}"
			fi
		fi
	done
	_fs_path_join_out="$_fp_acc"
}

# @description Walk upward from `<start_dir>` to `/` looking for `<dir>/<marker_relpath>`,
#   populating `<out_var>` with the matching canonical directory.
#
# @example
#   path_walk_up proj_root "$PWD" "libsh.bash"
#
# @arg $1 string Name of caller variable (`local -n`) to receive the matching directory.
# @arg $2 string Starting directory path (defaults to `$PWD`).
# @arg $3 string Relative file or directory marker to test at each ancestor.
# @exitcode 0 Matching ancestor directory found and stored in `<out_var>`.
# @exitcode 1 Marker not found before reaching `/` or invalid starting directory.
path_walk_up() {
	local -n _fs_path_walk_up_out="$1"
	local _fp_start="${2:-$PWD}"
	local _fp_marker="${3:-}"
	[[ -n "$_fp_start" && -n "$_fp_marker" ]] || return 1

	local _fp_cur=""
	path_resolve _fp_cur "$_fp_start" || return 1
	[[ -d "$_fp_cur" ]] || path_dir _fp_cur "$_fp_cur"

	while [[ -n "$_fp_cur" ]]; do
		if [[ -e "${_fp_cur%/}/${_fp_marker}" ]]; then
			_fs_path_walk_up_out="$_fp_cur"
			return 0
		fi
		[[ "$_fp_cur" == "/" ]] && break
		_fp_cur="${_fp_cur%/*}"
		[[ -z "$_fp_cur" ]] && _fp_cur="/"
	done
	return 1
}

# @description Return 0 if canonical `<child_path>` resides within (or equals) canonical `<parent_dir>`.
#
# @example
#   path_is_within "$target_file" "$SANDBOX" && rm -rf -- "$target_file"
#
# @arg $1 string Candidate child path.
# @arg $2 string Parent directory boundary.
# @exitcode 0 `<child_path>` is inside or equal to `<parent_dir>`.
# @exitcode 1 `<child_path>` is outside `<parent_dir>` or cannot be resolved.
path_is_within() {
	local _fp_child="" _fp_parent=""
	path_resolve _fp_child "${1:-}" || return 1
	path_resolve _fp_parent "${2:-}" || return 1
	[[ "$_fp_parent" == "/" ]] && return 0
	[[ "$_fp_child" == "$_fp_parent" || "$_fp_child" == "${_fp_parent}/"* ]]
}
