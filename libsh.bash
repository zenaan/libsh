# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file libsh.bash
# @version 0.5.2
# @brief Fast zero-fork GNU Bash 5.0+ library and module loader, tracker, and installer, and asset locator.
# @description Core LibSH library and module loader, dependency manager, introspector, and prefix installer.
#   Provides hierarchical library and module-directory importing (`libsh source`,
#   `libsh source -r|--recurse`), relative sibling loading (`libsh source --rel`,
#   `libsh locate --rel`), zero-boilerplate include guards (`libsh guard`),
#   circular dependency detection, zero-fork library and module discovery & shdoc introspection
#   (`libsh search`, `libsh doc|info`, `libsh status <target> -v`), dependency graph
#   inspection (`libsh list [.|sourced|loaded|paths|tree|all] ...`), live library
#   reloading (`libsh reload [--core|libsh|<lib>|--all]`), manifest-tracked
#   prefix installation (`libsh install`, `libsh uninstall`), and LIBSH_PATH asset finding,
#   and `-f|--fuzzy` and `-i|--ignore-case` `search`, and `-E|--regex` `locate` and `search`,
#   `version --min <target>` requirements declarations.
#   All subcommands accept options in any position before `--`.
#   Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
#   `source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).

# POSIX compliant check: Ensure Bash 5.0+ (required for 'local -n' namerefs and 'declare -gA')
if [ -z "${BASH_VERSION:-}" ] || \
	[ "${BASH_VERSINFO[0]}" -lt 5 ] || \
	{ [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -lt 0 ]; }; then
	printf 'FATAL: libsh.bash requires Bash 5.0 or newer (running: %s)\n' \
		"${BASH_VERSION:-non-bash shell}" >&2
	# shellcheck disable=SC2317
	return 1 2>/dev/null || exit 1
fi

# Guard against double sourcing
[[ -n "${_LIBSH_CORE_LOADED:-}" ]] && return 0
_LIBSH_CORE_LOADED=1
LIBSH_VERSION="0.5.2"
_LIBSH_CORE_MTIME="$(command date -u -r "${BASH_SOURCE[0]}" +%s 2>/dev/null || builtin printf '0')"

# Resolve the canonical physical file path (directory + filename) into a nameref variable.
# Usage: _libsh_resolve_path <out_var_name> <file_path>
_libsh_resolve_path() {
	local -n _libsh_resolve_path_out="$1"
	local _lrp_src="$2" _lrp_dir="" _lrp_base=""

	# If the file itself is a symlink, resolve its final physical target first
	if [[ -L "$_lrp_src" ]]; then
		_lrp_src="$(command readlink -f -- "$_lrp_src")" || return 1
	fi

	if [[ "$_lrp_src" == */* ]]; then
		_lrp_dir="${_lrp_src%/*}"
		_lrp_dir="${_lrp_dir:-/}"
		_lrp_base="${_lrp_src##*/}"
	else
		_lrp_dir="$PWD"
		_lrp_base="$_lrp_src"
	fi

	# Canonicalise intermediate directory symlinks and relative segments (.. / .)
	if [[ "$_lrp_dir" != /* || "$_lrp_dir" == *..* || "$_lrp_dir" == *./* || -L "$_lrp_dir" ]]; then
		[[ "$_lrp_dir" == -* ]] && _lrp_dir="./$_lrp_dir"
		_lrp_dir="$(builtin unset CDPATH; builtin cd -P "$_lrp_dir" 2>/dev/null && builtin printf '%s' "$PWD")" || return 1
	fi

	_libsh_resolve_path_out="${_lrp_dir}/${_lrp_base}"
}

# 1. Resolve LIBSH_HOME if unset (canonical physical path) i.e caller relies on fallback
if [[ -z "${LIBSH_HOME:-}" ]]; then
	_libsh_root_file=""
	_libsh_resolve_path _libsh_root_file "${BASH_SOURCE[0]}" || return 1 2>/dev/null || exit 1
	LIBSH_HOME="${_libsh_root_file%/*}"
	builtin unset _libsh_root_file
fi
export LIBSH_HOME

# 2. Initialize LIBSH_PATH if unset (preserves developer overrides)
: "${LIBSH_PATH:="$LIBSH_HOME/lib"}"
export LIBSH_PATH

# Registries: already-loaded (sourced) libraries, declared --min versions, doc-scannable extensions:
#   - Physical path key -> 1
#   - Logical stem key (path without .bash/.sh) -> actual loaded physical path
#   - Request alias key -> 1
[[ -v _LIBSH_LOADED ]]     || declare -gA _LIBSH_LOADED=()
[[ -v _LIBSH_REQ_TARGET ]] || declare -gA _LIBSH_REQ_TARGET=()           # Maps request key (e.g. "core/msg") -> canonical target path
[[ -v _LIBSH_DEP_SEEN ]]   || declare -gA _LIBSH_DEP_SEEN=()             # Deduplicates "caller|target" edges
[[ -v _LIBSH_LOAD_ORDER ]] || declare -ga _LIBSH_LOAD_ORDER=()
[[ -v _LIBSH_DEPS ]]       || declare -ga _LIBSH_DEPS=()                 # Map dependency edges
[[ -v _LIBSH_LOADING ]]    || declare -gA _LIBSH_LOADING=()              # Maps canonical path -> 1 while actively sourcing
[[ -v _LIBSH_LOAD_STACK ]] || declare -ga _LIBSH_LOAD_STACK=()           # Ordered active import chain for cycle diagnostics

[[ -v _LIBSH_MIN_VERSIONS ]] || declare -gA _LIBSH_MIN_VERSIONS=()       # Canonical path -> highest satisfied --min version
[[ -v _LIBSH_SCANNABLE_EXTS ]] || declare -gA _LIBSH_SCANNABLE_EXTS=()   # doc|info scannable extensions
_LIBSH_SCANNABLE_LOADED=0

# Load scannable text extensions from $LIBSH_HOME/etc/scannable-exts.conf (once per shell).
_libsh_load_scannable_exts() {
	(( _LIBSH_SCANNABLE_LOADED )) && return 0
	_LIBSH_SCANNABLE_LOADED=1

	local conf="${LIBSH_HOME:-}/etc/scannable-exts.conf"
	if [[ -r "$conf" ]]; then
		local line=""
		while IFS= builtin read -r line || [[ -n "$line" ]]; do
			line="${line%%#*}"
			line="${line#"${line%%[![:space:]]*}"}"
			line="${line%"${line##*[![:space:]]}"}"
			[[ -z "$line" ]] && continue
			[[ "$line" != .* ]] && line=".${line}"
			_LIBSH_SCANNABLE_EXTS["${line,,}"]=1
		done < "$conf"
	else
		local ext=""
		for ext in .bash .sh .py .awk .pl .rb .lua .tcl .r .yaml .yml .toml .conf .cfg .ini .env .properties .txt .md; do
			_LIBSH_SCANNABLE_EXTS["$ext"]=1
		done
	fi
}

# Return 0 if $file is a safe, non-binary text file eligible for shdoc header scanning.
_libsh_is_scannable_text() {
	local file="$1"
	[[ -f "$file" && -r "$file" ]] || return 1

	local base="${file##*/}"
	# Has an extension: require it to be on the allow-list
	if [[ "$base" == *.* && "$base" != .* ]]; then
		_libsh_load_scannable_exts
		local ext=".${base##*.}"
		[[ -n "${_LIBSH_SCANNABLE_EXTS[${ext,,}]:-}" ]] || return 1
	fi

	# Always inspect the first 512 bytes for binary/NUL control characters
	# (even for allow-listed extensions, hardening against spoofed binary files).
	local raw="" sample="" clean=""
	IFS= builtin read -r -N 512 raw < "$file" || true
	[[ -n "$raw" ]] || return 1

	# Strip allowed whitespace (\t, \n, \r) and reject any remaining ASCII control characters
	clean="${raw//[$'\t\n\r']/}"
	if [[ "$clean" == *[[:cntrl:]]* ]]; then
		return 1
	fi

	# Detect NUL bytes: `read -d ''` stops at the first NUL, whereas `read -N 512` strips NULs
	# and continues reading up to 512 bytes; if they differ, a NUL byte was present.
	IFS= builtin read -r -d '' -n 512 sample < "$file" || true
	[[ "$raw" == "$sample" ]] || return 1
	return 0
}

_libsh_record_edge() {
	local caller="$1" target="$2"
	local edge_key="${caller}|${target}"

	if [[ -z "${_LIBSH_DEP_SEEN[$edge_key]:-}" ]]; then
		_LIBSH_DEP_SEEN["$edge_key"]=1
		_LIBSH_DEPS+=("${caller} -> ${target}")
	fi
}

# Compute the canonical hierarchical guard variable name for a file path into a nameref.
# Strips LIBSH_HOME (or matching LIBSH_PATH prefix) and normalises to _LIBSH_GUARD_<PATH>.
#
# Checks LIBSH_PATH directories first, and falls back to LIBSH_HOME only if no LIBSH_PATH entry matched.
_libsh_guard_varname() {
	local -n _libsh_guard_varname_out="$1"
	local file_path="$2"
	local rel="$file_path"
	local matched=0

	# 1. Strip matching LIBSH_PATH directory prefix first (e.g. $LIBSH_HOME/lib/)
	if [[ -n "${LIBSH_PATH:-}" ]]; then
		local -a extra_dirs=()
		local dir=""
		IFS=':' builtin read -ra extra_dirs <<< "$LIBSH_PATH"
		for dir in "${extra_dirs[@]}"; do
			[[ -z "$dir" ]] && continue
			dir="${dir%/}"
			if [[ "$rel" == "${dir}/"* ]]; then
				rel="${rel#"${dir}/"}"
				matched=1
				break
			fi
		done
	fi

	# 2. Fallback: strip LIBSH_HOME prefix if not inside LIBSH_PATH
	if (( ! matched )) && [[ -n "${LIBSH_HOME:-}" && "$rel" == "${LIBSH_HOME}/"* ]]; then
		rel="${rel#"${LIBSH_HOME}/"}"
	fi

	# Strip extension (.bash / .sh)
	rel="${rel%.*}"

	# Replace non-alphanumeric chars (/, -, .) with underscores and uppercase
	rel="${rel//[^a-zA-Z0-9_]/_}"
	_libsh_guard_varname_out="_LIBSH_GUARD_${rel^^}"
}


# Library include-guard helper (zero-fork when already loaded, reload-friendly).
# Usage at top of any library file:
#   libsh guard && return 0
_libsh_guard() {
	local caller_file="" guard_var="" bash_source=""
	_libsh_caller bash_source
	_libsh_resolve_path caller_file "$bash_source" || return 1
	_libsh_guard_varname guard_var "$caller_file"

	# Return 0 ("already included -> caller should return 0") if guard is set
	[[ -n "${!guard_var:-}" ]] && return 0

	# Otherwise mark as included and return 1 ("proceed with loading file")
	builtin printf -v "$guard_var" '1'
	return 1
}

# Internal helper: resolve a library (asset_mode=0) or asset/module/library (asset_mode=1)
# across LIBSH_PATH into a nameref.
# Usage: _libsh_find_lib <out_var> <req> [asset_mode=0|1]
_libsh_find_lib() {
	local -n _libsh_find_lib_out="$1"
	local req="$2"
	local asset_mode="${3:-0}"
	local candidate="" search_dir="" ext=""
	local -a search_dirs=()
	local -a candidates=()

	if [[ "$req" == /* ]]; then
		local dir_part="${req%/*}"
		search_dirs=("${dir_part:-/}")
		req="${req##*/}"
	elif [[ -n "${LIBSH_PATH:-}" ]]; then
		IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
	fi

	if (( asset_mode )); then
		# Asset mode: explicit extension first; otherwise check .bash -> .sh -> exact file
		if [[ "${req##*/}" == *.* ]]; then
			candidates=("$req")
		else
			candidates=("${req}.bash" "${req}.sh" "$req")
		fi
	else
		# Library mode: explicit .bash/.sh first, otherwise infer .bash then .sh
		if [[ "$req" == *.bash || "$req" == *.sh ]]; then
			candidates=("$req")
		else
			candidates=("${req}.bash" "${req}.sh")
		fi
	fi

	for search_dir in "${search_dirs[@]}"; do
		[[ -z "$search_dir" ]] && continue
		for ext in "${candidates[@]}"; do
			candidate="${search_dir}/${ext}"
			if [[ -f "$candidate" && -r "$candidate" ]]; then
				if _libsh_resolve_path _libsh_find_lib_out "$candidate"; then
					return 0
				fi
			fi
		done
	done

	return 1
}

# Validate POSIX ERE pattern syntax once before scanning (returns 1 on invalid regex).
_libsh_validate_regex() {
	local pat="$1" rc=0
	# shellcheck disable=SC2319
	[[ "" =~ $pat ]] || rc=$?
	if (( rc == 2 )); then
		builtin printf 'FATAL: libsh: invalid regular expression "%s"\n' "$pat" >&2
		return 1
	fi
	return 0
}

# Locate an asset, module or library across LIBSH_PATH (or relative to caller with --rel,
# or substring/regex search across LIBSH_PATH with -f|--fuzzy / -E|--regex).
_libsh_locate() {
	local rel=0 fuzzy=0 regex=0 ignore_case=0 null_sep=0 recurse=0
	local -a args=()
	while (( $# > 0 )); do
		case "$1" in
			--rel)            rel=1; shift ;;
			-f|--fuzzy)       fuzzy=1; shift ;;
			-E|--regex)       regex=1; fuzzy=1; shift ;;
			-i|--ignore-case) ignore_case=1; shift ;;
			-0|--null)        null_sep=1; shift ;;
			-r|--recurse)     recurse=1; shift ;;
			--)               shift; args+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh locate: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) args+=("$1"); shift ;;
		esac
	done

	if [[ ${#args[@]} -ne 1 || -z "${args[0]:-}" ]]; then
		builtin printf 'Usage: libsh locate [-r|--recurse] [--rel] [-f|--fuzzy] [-E|--regex] [-i|--ignore-case] [-0|--null] <asset_or_module_or_lib>\n' >&2
		return 1
	fi

	if (( rel && fuzzy )); then
		builtin printf 'FATAL: libsh locate: --rel and -f|--fuzzy|-E|--regex cannot be combined\n' >&2
		return 1
	fi

	local req="${args[0]}" target=""

	if (( fuzzy )); then
		if (( regex )); then
			_libsh_validate_regex "$req" || return 1
		fi

		local -a search_dirs=() find_opts=(-maxdepth 1)
		(( recurse )) && find_opts=()
		local -A seen_rel=()
		local search_dir="" file="" rel_path="" canon="" found=0 matched=0
		local needle="$req"
		(( ignore_case && ! regex )) && needle="${req,,}"

		local had_nocasematch=0
		if (( ignore_case && regex )); then
			builtin shopt -q nocasematch && had_nocasematch=1
			builtin shopt -s nocasematch
		fi

		if [[ -n "${LIBSH_PATH:-}" ]]; then
			IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
		fi

		for search_dir in "${search_dirs[@]}"; do
			[[ -z "$search_dir" || ! -d "$search_dir" ]] && continue
			search_dir="${search_dir%/}"
			while IFS= builtin read -r -d '' file; do
				rel_path="${file#"$search_dir"/}"
				[[ -n "${seen_rel[$rel_path]:-}" ]] && continue
				matched=0
				if (( regex )); then
					[[ "$rel_path" =~ $req ]] && matched=1
				elif (( ignore_case )); then
					[[ "${rel_path,,}" == *"$needle"* ]] && matched=1
				else
					[[ "$rel_path" == *"$needle"* ]] && matched=1
				fi
				if (( matched )); then
					seen_rel["$rel_path"]=1
					if _libsh_resolve_path canon "$file"; then
						if (( null_sep )); then
							builtin printf '%s\0' "$canon"
						else
							builtin printf '%s\n' "$canon"
						fi
						found=1
					fi
				fi
			done < <(command find -L "$search_dir" -mindepth 1 "${find_opts[@]}" \( -type f -o -type d \) ! -name '.*' -print0 | LC_ALL=C command sort -z)
		done

		(( ignore_case && regex && ! had_nocasematch )) && builtin shopt -u nocasematch

		(( found )) && return 0
		return 2
	fi

	if (( rel )); then
		local caller_file="" bash_source=""
		_libsh_caller bash_source
		if [[ "$bash_source" == "<main>" ]]; then
			builtin printf 'FATAL: libsh locate --rel cannot be used from an interactive shell.\n' >&2
			return 1
		fi
		_libsh_resolve_path caller_file "$bash_source" || return

		local caller_dir="${caller_file%/*}"
		local base="${caller_dir}/${req}"
		if [[ "$req" == */ ]]; then
			local dir_base="${base%/}"
			if [[ -d "$dir_base" ]]; then
				_libsh_resolve_path target "$dir_base" || return
			elif (( recurse )); then
				local -a matches=()
				builtin mapfile -d '' -t matches < <(
					command find -L "$caller_dir" -mindepth 1 -type d ! -name '.*' -path "*/${req%/}" -print0 | LC_ALL=C command sort -z
				)
				(( ${#matches[@]} > 0 )) || return 2
				_libsh_resolve_path target "${matches[0]}" || return
			else
				return 2
			fi
		elif [[ "${req##*/}" == *.* ]]; then
			if [[ -f "$base" && -r "$base" ]]; then
				_libsh_resolve_path target "$base" || return
			elif (( recurse )); then
				local -a matches=()
				builtin mapfile -d '' -t matches < <(
					command find -L "$caller_dir" -mindepth 1 -type f ! -name '.*' -path "*/${req}" -print0 | LC_ALL=C command sort -z
				)
				(( ${#matches[@]} > 0 )) || return 2
				_libsh_resolve_path target "${matches[0]}" || return
			else
				return 2
			fi
		elif [[ -f "${base}.bash" && -r "${base}.bash" ]]; then
			_libsh_resolve_path target "${base}.bash" || return
		elif [[ -f "${base}.sh" && -r "${base}.sh" ]]; then
			_libsh_resolve_path target "${base}.sh" || return
		elif [[ -f "$base" && -r "$base" ]]; then
			_libsh_resolve_path target "$base" || return
		elif [[ -d "$base" ]]; then
			_libsh_resolve_path target "$base" || return
		elif (( recurse )); then
			local -a matches=()
			builtin mapfile -d '' -t matches < <(
				command find -L "$caller_dir" -mindepth 1 -type f ! -name '.*' \
					\( -path "*/${req}.bash" -o -path "*/${req}.sh" -o -path "*/${req}" \) -print0 | LC_ALL=C command sort -z
			)
			if (( ${#matches[@]} == 0 )); then
				builtin mapfile -d '' -t matches < <(
					command find -L "$caller_dir" -mindepth 1 -type d ! -name '.*' -path "*/${req}" -print0 | LC_ALL=C command sort -z
				)
			fi
			(( ${#matches[@]} > 0 )) || return 2
			_libsh_resolve_path target "${matches[0]}" || return
		else
			return 2
		fi
	else
		local mod_dir=""
		if [[ "$req" == */ ]]; then
			if _libsh_find_module_dir mod_dir "${req%/}"; then
				target="$mod_dir"
			elif (( recurse )); then
				local -a search_dirs=() matches=()
				local search_dir="" dir_req="${req%/}"
				if [[ "$dir_req" == /* ]]; then
					local dir_part="${dir_req%/*}"
					search_dirs=("${dir_part:-/}")
					dir_req="${dir_req##*/}"
				elif [[ -n "${LIBSH_PATH:-}" ]]; then
					IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
				fi
				for search_dir in "${search_dirs[@]}"; do
					[[ -z "$search_dir" || ! -d "$search_dir" ]] && continue
					search_dir="${search_dir%/}"
					builtin mapfile -d '' -t matches < <(
						command find -L "$search_dir" -mindepth 1 -type d ! -name '.*' -path "*/${dir_req}" -print0 | LC_ALL=C command sort -z
					)
					if (( ${#matches[@]} > 0 )); then
						_libsh_resolve_path target "${matches[0]}" || return
						break
					fi
				done
			fi
			[[ -n "$target" ]] || return 2
		elif ! _libsh_find_lib target "$req" 1; then
			if _libsh_find_module_dir mod_dir "$req"; then
				target="$mod_dir"
			else
				(( recurse )) || return 2
				local -a search_dirs=() matches=()
				local search_dir=""
				if [[ "$req" == /* ]]; then
					local dir_part="${req%/*}"
					search_dirs=("${dir_part:-/}")
					req="${req##*/}"
				elif [[ -n "${LIBSH_PATH:-}" ]]; then
					IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
				fi

				for search_dir in "${search_dirs[@]}"; do
					[[ -z "$search_dir" || ! -d "$search_dir" ]] && continue
					search_dir="${search_dir%/}"
					if [[ "${req##*/}" == *.* ]]; then
						builtin mapfile -d '' -t matches < <(
							command find -L "$search_dir" -mindepth 1 -type f ! -name '.*' -path "*/${req}" -print0 | LC_ALL=C command sort -z
						)
					else
						builtin mapfile -d '' -t matches < <(
							command find -L "$search_dir" -mindepth 1 -type f ! -name '.*' \
								\( -path "*/${req}.bash" -o -path "*/${req}.sh" -o -path "*/${req}" \) -print0 | LC_ALL=C command sort -z
						)
						if (( ${#matches[@]} == 0 )); then
							builtin mapfile -d '' -t matches < <(
								command find -L "$search_dir" -mindepth 1 -type d ! -name '.*' -path "*/${req}" -print0 | LC_ALL=C command sort -z
							)
						fi
					fi
					if (( ${#matches[@]} > 0 )); then
						_libsh_resolve_path target "${matches[0]}" || return
						break
					fi
				done
				[[ -n "$target" ]] || return 2
			fi
		fi
	fi

	if (( null_sep )); then
		builtin printf '%s\0' "$target"
	else
		builtin printf '%s\n' "$target"
	fi
}

# Internal helper: check physical/stem cache, warn on cross-extension collision, and source
_libsh_commit_and_source() {
	local target="$1"
	local alias_key="$2"
	local caller="$3"

	# Always record the dependency edge for this caller -> target
	_libsh_record_edge "$caller" "$target"

	# 1. Detect circular dependency (target is currently mid-load on the call stack)
	if [[ -n "${_LIBSH_LOADING[$target]:-}" ]]; then
		local chain="" item=""
		for item in "${_LIBSH_LOAD_STACK[@]}"; do
			chain+="${chain:+ -> }${item}"
		done
		builtin printf 'FATAL: Circular dependency detected: %s -> %s\n' \
			"$chain" "$target" >&2
		# Circular dependency (return exitcode 3)
		return 3
	fi

	# 2. Exact same physical file already fully loaded -> silent fast return
	if [[ -n "${_LIBSH_LOADED[$target]:-}" ]]; then
		_LIBSH_REQ_TARGET["$alias_key"]="$target"
		_LIBSH_LOADED["$alias_key"]=1
		return 0
	fi

	# 3. Check logical library stem (e.g. /opt/lib/core/posix-helper without .bash/.sh)
	local stem="${target%.*}"
	local existing="${_LIBSH_LOADED[$stem]:-}"
	if [[ -n "$existing" ]]; then
		builtin printf 'WARN:  libsh skipping "%s" (already satisfied by "%s")\n' \
			"$target" "$existing" >&2
		_LIBSH_REQ_TARGET["$alias_key"]="$target"
		_LIBSH_LOADED["$alias_key"]=1
		return 0
	fi

	# 4. Push onto active load stack before sourcing
	_LIBSH_LOADING["$target"]=1
	_LIBSH_LOAD_STACK+=("$target")

	local src_rc=0
	# shellcheck source=/dev/null
	. "$target" || src_rc=$?
	if (( src_rc != 0 )); then
		builtin unset '_LIBSH_LOADING[$target]'
		builtin unset '_LIBSH_LOAD_STACK[-1]'
		(( src_rc == 2 || src_rc == 3 )) && return "$src_rc"
		return 4
	fi

	# 5. Pop active load stack and commit caches only after clean load
	builtin unset '_LIBSH_LOADING[$target]'
	builtin unset '_LIBSH_LOAD_STACK[-1]'

	_LIBSH_REQ_TARGET["$alias_key"]="$target"
	_LIBSH_LOADED["$target"]=1
	_LIBSH_LOADED["$stem"]="$target"
	_LIBSH_LOADED["$alias_key"]=1

	_LIBSH_LOAD_ORDER+=("$target")
}

# Walk to find the actual source call, rather than libsh.bash
#
# • Remember that if you ever split libsh itself into multiple core files (e.g.
# libsh.bash sourcing libsh-reload.bash), _libsh_caller checking [[ "$src" !=
# "${BASH_SOURCE[0]}" ]] will only skip libsh.bash. Keep all core dispatcher
# functions inside libsh.bash so ${BASH_SOURCE[0]} stays accurate.
#
_libsh_caller() {
	local -n _libsh_caller_out="$1"
	local _lc_src=""
	for _lc_src in "${BASH_SOURCE[@]}"; do
		if [[ "$_lc_src" != "${BASH_SOURCE[0]}" ]]; then
			_libsh_caller_out="$_lc_src"
			return 0
		fi
	done
	_libsh_caller_out="<main>"
}

# Load a library file or module directory via LIBSH_HOME or LIBSH_PATH.
# Infers .bash then .sh if omitted; sources directory modules flat or recursively (-r|--recurse).
_libsh_source() {
	local rel=0 recurse=0 optional=0
	local -a args=()

	while (( $# > 0 )); do
		case "$1" in
			--rel)                     rel=1; shift ;;
			-r|--recurse)              recurse=1; shift ;;
			-o|--optional|--if-exists) optional=1; shift ;;
			--)                        shift; args+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh source: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) args+=("$1"); shift ;;
		esac
	done

	if [[ ${#args[@]} -eq 0 ]]; then
		builtin printf 'Usage: libsh source [-r|--recurse] [--rel] [-o|--optional] <library_or_module>...\n' >&2
		return 1
	fi

	local bash_source="" caller_file=""
	_libsh_caller bash_source
	if (( rel )); then
		if [[ "$bash_source" == "<main>" ]]; then
			builtin printf 'FATAL: libsh source --rel cannot be used from an interactive shell.\n' >&2
			return 1
		fi
		_libsh_resolve_path caller_file "$bash_source" || return
	fi

	local req="" target="" mod_dir=""
	for req in "${args[@]}"; do
		if (( recurse )); then
			if ! _libsh_find_module_dir mod_dir "${req%/}" "$caller_file"; then
				(( optional )) && continue
				builtin printf 'FATAL: libsh source -r|--recurse requires a module directory, not found: "%s"\n' "$req" >&2
				# Not-found paths (return exitcode 2)
				return 2
			fi
			_libsh_source_dir "$mod_dir" 1 "$bash_source" || return
			continue
		fi

		if (( rel )); then
			if [[ "$req" == */ ]]; then
				if ! _libsh_find_module_dir mod_dir "${req%/}" "$caller_file"; then
					(( optional )) && continue
					builtin printf 'FATAL: libsh source --rel cannot locate module directory "%s"\n' "$req" >&2
					return 2
				fi
				_libsh_source_dir "$mod_dir" 0 "$bash_source" || return
			elif _libsh_find_module_dir mod_dir "$req" "$caller_file"; then
				_libsh_source_dir "$mod_dir" 0 "$bash_source" || return
			else
				_libsh_source_rel "$req" "$caller_file" "$bash_source" "$optional" || return
			fi
			continue
		fi

		# Explicit trailing '/' resolves strictly as a module directory (bypassing library lookup)
		if [[ "$req" == */ ]]; then
			if _libsh_find_module_dir mod_dir "${req%/}"; then
				_libsh_source_dir "$mod_dir" 0 "$bash_source" || return
			else
				(( optional )) && continue
				builtin printf 'FATAL: libsh source (.) cannot locate module directory "%s" (LIBSH_PATH=%s)\n' \
					"$req" "${LIBSH_PATH:-<unset>}" >&2
				return 2
			fi
			continue
		fi

		# Fast-path: already resolved this library request key
		target="${_LIBSH_REQ_TARGET[$req]:-}"
		if [[ -n "$target" ]]; then
			_libsh_record_edge "$bash_source" "$target"
			continue
		fi

		if _libsh_find_lib target "$req"; then
			_libsh_commit_and_source "$target" "$req" "$bash_source" || return
		elif _libsh_find_module_dir mod_dir "$req"; then
			_libsh_source_dir "$mod_dir" 0 "$bash_source" || return
		else
			(( optional )) && continue
			builtin printf 'FATAL: libsh source (.) cannot locate "%s" (LIBSH_PATH=%s)\n' \
				"$req" "${LIBSH_PATH:-<unset>}" >&2
			# Not-found paths (return exitcode 2)
			return 2
		fi
	done
}

# Load a library relative to the directory of the calling file - infers .bash then .sh if omitted
_libsh_source_rel() {
	local req="$1" caller_file="$2" bash_source="$3" optional="${4:-0}"
	local base="${caller_file%/*}/${req}"
	local target=""

	local cached_target="${_LIBSH_REQ_TARGET[$base]:-}"
	if [[ -n "$cached_target" ]]; then
		_libsh_record_edge "$bash_source" "$cached_target"
		return 0
	fi

	if [[ "$base" == *.bash || "$base" == *.sh ]]; then
		[[ -r "$base" ]] && target="$base"
	elif [[ -r "${base}.bash" ]]; then
		target="${base}.bash"
	elif [[ -r "${base}.sh" ]]; then
		target="${base}.sh"
	fi

	if [[ -z "$target" ]]; then
		(( optional )) && return 0
		builtin printf 'FATAL: libsh source --rel cannot read "%s" (.bash/.sh)\n' "$base" >&2
		# Not-found paths (return exitcode 2)
		return 2
	fi

	local canonical_target=""
	_libsh_resolve_path canonical_target "$target" || return

	_libsh_commit_and_source "$canonical_target" "$base" "$bash_source"
}

# Reload libsh.bash core (`--core` | `libsh`), a specific library, or `--all` (core + all loaded libraries).
# Note: Only works cleanly for libraries whose include guards and variables are not 'readonly'.
_libsh_reload() {
	local all=0 core=0
	local -a args=()

	while (( $# > 0 )); do
		case "$1" in
			--all)  all=1; shift ;;
			--core) core=1; shift ;;
			--) shift; args+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh reload: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) args+=("$1"); shift ;;
		esac
	done

	if (( all && (core || ${#args[@]} > 0) )) || (( core && ${#args[@]} > 0 )) || (( ! all && ! core && ${#args[@]} != 1 )); then
		builtin printf 'Usage: libsh reload <--core | libsh | <lib_name_or_path> | --all>\n' >&2
		return 1
	fi

	local req="${args[0]:-}"
	(( core )) && req="--core"
	(( all ))  && req="--all"

	# Reload libsh.bash core itself in-place (and completions if interactive)
	if [[ "$req" == "--core" || "$req" == "libsh" ]]; then
		local core_file="${LIBSH_HOME}/libsh.bash"
		if [[ ! -r "$core_file" ]]; then
			builtin printf 'FATAL: libsh reload: cannot locate "%s"\n' "$core_file" >&2
			# Not-found paths (return exitcode 2)
			return 2
		fi
		local prev_ver="${LIBSH_VERSION:-unknown}"
		export LIBSH_DIRTY=1
		builtin unset _LIBSH_CORE_LOADED
		# shellcheck source=/dev/null
		. "$core_file" || return
		if [[ "$prev_ver" != "${LIBSH_VERSION:-unknown}" ]]; then
			builtin printf 'INFO:  Reloaded core "%s" (%s -> %s, LIBSH_DIRTY=1)\n' \
				"$core_file" "$prev_ver" "$LIBSH_VERSION" >&2
		else
			builtin printf 'INFO:  Reloaded core "%s" (%s, LIBSH_DIRTY=1)\n' \
				"$core_file" "$LIBSH_VERSION" >&2
		fi
		return 0
	fi

	# Reload core first, then every currently loaded library in exact load order
	if [[ "$req" == "--all" ]]; then
		_libsh_reload --core || return
		local -a snapshot=("${_LIBSH_LOAD_ORDER[@]}")
		local lib=""
		for lib in "${snapshot[@]}"; do
			_libsh_reload "$lib" || return
		done
		return 0
	fi

	# Resolve target path
	local target=""
	if ! _libsh_find_lib target "$req"; then
		builtin printf 'FATAL: libsh reload cannot locate "%s"\n' "$req" >&2
		# Not-found paths (return exitcode 2)
		return 2
	fi

	local stem="${target%.*}"

	# Evict all cache entries pointing to this target or its stem
	local key=""
	for key in "${!_LIBSH_LOADED[@]}"; do
		if [[ "$key" == "$target" || "$key" == "$stem" || "${_LIBSH_LOADED[$key]}" == "$target" ]]; then
			builtin unset '_LIBSH_LOADED[$key]'  # advanced unset usage :)
		fi
	done
	for key in "${!_LIBSH_REQ_TARGET[@]}"; do
		if [[ "$key" == "$target" || "$key" == "$stem" || "${_LIBSH_REQ_TARGET[$key]}" == "$target" ]]; then
			builtin unset '_LIBSH_REQ_TARGET[$key]'
			builtin unset '_LIBSH_LOADED[$key]'
		fi
	done

	# Also clear conventional non-readonly per-file guard (e.g. _LIBSH_AUDIO_INCLUDED)
	local guard_var=""
	_libsh_guard_varname guard_var "$target"
	builtin unset "$guard_var" 2>/dev/null || true

	# Remove old entry from _LIBSH_LOAD_ORDER so it doesn't duplicate on re-add
	local -a new_order=()
	local item=""
	for item in "${_LIBSH_LOAD_ORDER[@]}"; do
		[[ "$item" != "$target" ]] && new_order+=("$item")
	done
	_LIBSH_LOAD_ORDER=("${new_order[@]}")

	export LIBSH_DIRTY=1
	builtin printf 'INFO:  Reloading "%s" (LIBSH_DIRTY=1)\n' "$target" >&2
	local bash_source=""
	_libsh_caller bash_source
	_libsh_commit_and_source "$target" "$req" "${bash_source:-<interactive>}"
}

# Resolve a module directory across LIBSH_PATH (or relative to caller) into a nameref.
# Usage: _libsh_find_module_dir <out_var> <req> [rel_caller_file]
_libsh_find_module_dir() {
	local -n _libsh_find_module_dir_out="$1"
	local req="$2"
	local caller_file="${3:-}"
	local candidate="" search_dir=""
	local -a search_dirs=()

	if [[ -n "$caller_file" ]]; then
		search_dirs=("${caller_file%/*}")
	elif [[ "$req" == /* ]]; then
		search_dirs=("/")
		req="${req#/}"
	elif [[ -n "${LIBSH_PATH:-}" ]]; then
		IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
	fi

	for search_dir in "${search_dirs[@]}"; do
		[[ -z "$search_dir" ]] && continue
		candidate="${search_dir%/}/${req}"
		if [[ -d "$candidate" ]]; then
			[[ "$candidate" == -* ]] && candidate="./$candidate"
			_libsh_find_module_dir_out="$(builtin unset CDPATH; builtin cd -P "$candidate" 2>/dev/null && builtin printf '%s' "$PWD")" || return 1
			return 0
		fi
	done

	return 1
}

# Resolve the winning .module.bash (or .module.sh) metadata file for a module directory across LIBSH_PATH (or single_dir).
# Usage: _libsh_find_module_meta <out_var> <req> [single_dir]
# NOTE: TODO: If/when LibSH contains or supports actual POSIX libraries in LibSH modules, the .module.sh metadata file needs to be parsed **in addition** to the .module.bash file.
_libsh_find_module_meta() {
	local -n _lfmm_out="$1"
	local req="${2%/}"
	local single_dir="${3:-}"
	local -a cand_dirs=()

	if [[ -n "$single_dir" ]]; then
		cand_dirs=("${single_dir%/}")
	elif [[ "$req" == /* ]]; then
		cand_dirs=("$req")
	elif [[ -n "${LIBSH_PATH:-}" ]]; then
		local -a search_dirs=()
		local sdir=""
		IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
		for sdir in "${search_dirs[@]}"; do
			[[ -z "$sdir" ]] && continue
			cand_dirs+=("${sdir%/}/${req#/}")
		done
	fi

	local cdir="" meta="" ext=""
	for cdir in "${cand_dirs[@]}"; do
		for ext in .module.bash .module.sh; do
			meta="${cdir}/${ext}"
			if [[ -f "$meta" && -r "$meta" ]]; then
				_libsh_resolve_path _lfmm_out "$meta" && return 0
			fi
		done
	done
	return 1
}

# Source all non-hidden, non-private (.bash/.sh) libraries inside a module directory.
# Usage: _libsh_source_dir <dir_path> <recurse=0|1> <caller_file>
_libsh_source_dir() {
	local dir_path="$1"
	local recurse="$2"
	local bash_source="$3"
	local -a find_opts=(-maxdepth 1)
	(( recurse )) && find_opts=()

	local -a files=()
	builtin mapfile -d '' -t files < <(
		command find -L "$dir_path" "${find_opts[@]}" -type f \
			! -name '.*' ! -name '_*' \
			\( -name '*.bash' -o -name '*.sh' \) -print0 | LC_ALL=C command sort -z
	)

	local file=""
	for file in "${files[@]}"; do
		_libsh_commit_and_source "$file" "$file" "$bash_source" || return
	done
}

# Return 0 if canonical path matches optional filter prefix(es) and depth rules.
# Usage: _libsh_list_is_visible <path> <recurse> [prefix...]
_libsh_list_is_visible() {
	local path="$1" recurse="${2:-0}"
	shift 2 || true

	local dir="" rel="" pfx="" sub_rel=""
	local -a search_dirs=()
	IFS=':' builtin read -ra search_dirs <<< "${LIBSH_PATH:-}"

	for dir in "${search_dirs[@]}"; do
		[[ -z "$dir" ]] && continue
		dir="${dir%/}"
		if [[ "$path" == "$dir"/* ]]; then
			rel="${path#"$dir"/}"

			# No filter prefixes: apply depth check relative to LIBSH_PATH root
			if (( $# == 0 )); then
				(( recurse )) && return 0
				local stripped="${rel#*/}"
				[[ "$stripped" != */* ]] && return 0
				return 1
			fi

			# Check against each requested module/library prefix
			for pfx in "$@"; do
				pfx="${pfx#/}"
				pfx="${pfx%/}"
				if [[ "$rel" == "$pfx" || "$rel" == "$pfx.bash" || "$rel" == "$pfx.sh" ]]; then
					return 0
				fi
				if [[ "$rel" == "$pfx"/* ]]; then
					(( recurse )) && return 0
					sub_rel="${rel#"$pfx"/}"
					[[ "$sub_rel" != */* ]] && return 0
				fi
			done
			return 1
		fi
	done

	# Outside LIBSH_PATH (e.g. direct path): visible only when no prefix filter is set
	(( $# == 0 ))
}

# Print all loaded libraries in exact chronological load order
_libsh_list_loaded() {
	local recurse="${1:-0}" null_sep="${2:-0}" show_doc="${3:-0}" full="${4:-0}"
	shift 4 || true
	local target=""
	local -a visible=()
	for target in "${_LIBSH_LOAD_ORDER[@]}"; do
		_libsh_list_is_visible "$target" "$recurse" "$@" || continue
		visible+=("$target")
	done

	if (( null_sep )); then
		for target in "${visible[@]}"; do
			builtin printf '%s\0' "$target"
		done
		return 0
	fi

	builtin printf 'Loaded libraries (%d):\n' "${#visible[@]}"
	for target in "${visible[@]}"; do
		if (( show_doc || full )); then
			_libsh_parse_doc "$target" "$full" 0
			if (( full )); then
				builtin printf '  %s\n' "$target"
				[[ -n "$_LIBSH_DOC_BRIEF" ]] && builtin printf '    Brief: %s\n' "$_LIBSH_DOC_BRIEF"
				[[ -n "$_LIBSH_DOC_DESC" ]]  && builtin printf '    Desc:  %s\n' "$_LIBSH_DOC_DESC"
				if (( ${#_LIBSH_DOC_FUNCS[@]} > 0 )); then
					builtin printf '    Funcs: %s\n' "${_LIBSH_DOC_FUNCS[*]}"
				fi
			elif [[ -n "$_LIBSH_DOC_BRIEF" ]]; then
				builtin printf '  %-44s %s\n' "$target" "$_LIBSH_DOC_BRIEF"
			else
				builtin printf '  %s\n' "$target"
			fi
		else
			builtin printf '  %s\n' "$target"
		fi
	done
}

# Print the full dependency graph showing which file required each library
_libsh_list_tree() {
	local recurse="${1:-0}"; shift || true
	local edge="" caller="" target=""
	local -a visible=()
	for edge in "${_LIBSH_DEPS[@]}"; do
		caller="${edge%% -> *}"
		target="${edge#* -> }"
		_libsh_list_is_visible "$target" "$recurse" "$@" || continue
		if [[ "$caller" != "<main>" ]]; then
			_libsh_list_is_visible "$caller" "$recurse" "$@" || continue
		fi
		visible+=("$edge")
	done

	builtin printf 'Dependency graph (%d edges):\n' "${#visible[@]}"
	for edge in "${visible[@]}"; do
		builtin printf '  %s\n' "$edge"
	done
}

# Resolve the winning LIBSH_PATH root and any lower-priority (or same-root .sh) shadowed files.
# Usage: _libsh_resolve_origins <out_origin> <out_shadows_arr> <canon_path> [req]
_libsh_resolve_origins() {
	local -n _lro_origin="$1"
	local -n _lro_shadows="$2"
	local canon_path="$3"
	local req="${4:-}"

	_lro_origin="<direct>"
	_lro_shadows=()

	[[ -n "${LIBSH_PATH:-}" ]] || return 0

	local -a search_dirs=()
	IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"

	local -A seen_canons=([$canon_path]=1)
	local dir="" canon_dir="" rel="" stem_rel="" cand="" cand_canon="" explicit_ext=0
	local -a candidates=()

	if [[ -n "$req" && "$req" != /* && "${req##*/}" == *.* ]]; then
		explicit_ext=1
	fi

	for dir in "${search_dirs[@]}"; do
		[[ -z "$dir" ]] && continue
		dir="${dir%/}"
		canon_dir="$dir"
		if [[ -d "$dir" && ( "$dir" != /* || "$dir" == *..* || "$dir" == *./* || -L "$dir" ) ]]; then
			[[ "$dir" == -* ]] && dir="./$dir"
			canon_dir="$(builtin unset CDPATH; builtin cd -P "$dir" 2>/dev/null && builtin printf '%s' "$PWD")" || continue
		fi

		# 1. Identify the winning LIBSH_PATH root (first root containing canon_path)
		if [[ -z "$rel" && "$canon_path" == "$canon_dir"/* ]]; then
			rel="${canon_path#"$canon_dir"/}"
			_lro_origin="$canon_dir"

			if (( explicit_ext )); then
				candidates=("$rel")
			elif [[ "$rel" == *.bash || "$rel" == *.sh ]]; then
				stem_rel="${rel%.*}"
				candidates=("${stem_rel}.bash" "${stem_rel}.sh")
			else
				candidates=("$rel")
			fi

			# Also check same-root .sh shadowed by .bash when extensionless
			if (( ! explicit_ext )) && [[ "$rel" == *.bash ]]; then
				cand="${canon_dir}/${stem_rel}.sh"
				if [[ -r "$cand" ]] && _libsh_resolve_path cand_canon "$cand"; then
					if [[ -z "${seen_canons[$cand_canon]:-}" ]]; then
						seen_canons["$cand_canon"]=1
						_lro_shadows+=("$cand_canon")
					fi
				fi
			fi
			continue
		fi

		# 2. Scan subsequent (lower-priority) LIBSH_PATH roots for shadowed matches
		if [[ -n "$rel" ]]; then
			for cand in "${candidates[@]}"; do
				if [[ -r "${dir}/${cand}" ]]; then
					if _libsh_resolve_path cand_canon "${dir}/${cand}"; then
						if [[ -z "${seen_canons[$cand_canon]:-}" ]]; then
							seen_canons["$cand_canon"]=1
							_lro_shadows+=("$cand_canon")
						fi
					fi
				fi
			done
		fi
	done
}

# Print LIBSH_PATH search roots in priority order and show which root satisfied each loaded library
_libsh_list_paths() {
	local recurse="${1:-0}"; shift || true
	local -a search_dirs=()
	IFS=':' builtin read -ra search_dirs <<< "${LIBSH_PATH:-}"

	builtin printf 'LIBSH_PATH search order:\n'
	local idx=1 dir=""
	for dir in "${search_dirs[@]}"; do
		[[ -z "$dir" ]] && continue
		builtin printf '  %d. %s\n' "$idx" "$dir"
		(( idx += 1 ))
	done

	local target=""
	local -a visible=()
	for target in "${_LIBSH_LOAD_ORDER[@]}"; do
		_libsh_list_is_visible "$target" "$recurse" "$@" || continue
		visible+=("$target")
	done

	builtin printf '\nLoaded library origins (%d):\n' "${#visible[@]}"
	local rel="" origin="" cand=""
	local -a shadows=()
	for target in "${visible[@]}"; do
		_libsh_resolve_origins origin shadows "$target"
		if [[ "$origin" != "<direct>" && "$target" == "$origin"/* ]]; then
			rel="${target#"$origin"/}"
			builtin printf '  %s  [%s]\n' "$rel" "$origin"
		else
			builtin printf '  %s  [%s]\n' "$target" "$origin"
		fi
		for cand in "${shadows[@]}"; do
			builtin printf '    (shadows %s)\n' "$cand"
		done
	done
}

_libsh_list() {
	local recurse=0 null_sep=0 show_doc=0 full=0
	local -a args=()
	while (( $# > 0 )); do
		case "$1" in
			-r|--recurse)        recurse=1; shift ;;
			-0|--null)           null_sep=1; shift ;;
			-d|--doc)            show_doc=1; shift ;;
			-v|--verbose|--full) full=1; shift ;;
			--)                  shift; args+=("$@"); break ;;
			-*)
				builtin printf 'libsh list: unknown option: %s\n' "$1" >&2
				return 1
				;;
			*) args+=("$1"); shift ;;
		esac
	done

	if [[ ${#args[@]} -eq 0 ]]; then
		builtin printf 'Usage: libsh list [-r|--recurse] [-d|--doc] [-v|--verbose|--full] [-0|--null] <.|sourced|loaded|tree|paths|all>... [library_or_module_or_prefix...]\n' >&2
		return 1
	fi

	local arg=""
	local -a resolved_cmds=() filters=()
	for arg in "${args[@]}"; do
		case "$arg" in
			.|sourced|loaded|source) resolved_cmds+=("loaded") ;;
			tree)                    resolved_cmds+=("tree") ;;
			paths)                   resolved_cmds+=("paths") ;;
			all)                     resolved_cmds+=("loaded" "paths" "tree") ;;
			*)                       filters+=("$arg") ;;
		esac
	done

	if (( ${#resolved_cmds[@]} == 0 )); then
		builtin printf 'libsh list: missing sub-command (expected one of: .|loaded|tree|paths|all)\n' >&2
		return 1
	fi

	if (( null_sep )); then
		if (( show_doc || full )); then
			builtin printf 'FATAL: libsh list: -0|--null cannot be combined with -d|--doc or -v|--verbose|--full\n' >&2
			return 1
		fi
		local cmd=""
		for cmd in "${resolved_cmds[@]}"; do
			if [[ "$cmd" != "loaded" ]]; then
				builtin printf 'FATAL: libsh list: -0|--null is only supported with .|sourced|loaded\n' >&2
				return 1
			fi
		done
	fi

	local first=1 cmd=""
	for cmd in "${resolved_cmds[@]}"; do
		(( first || null_sep )) || builtin printf '\n'
		first=0
		case "$cmd" in
			loaded) _libsh_list_loaded "$recurse" "$null_sep" "$show_doc" "$full" "${filters[@]}" ;;
			tree)   _libsh_list_tree "$recurse" "${filters[@]}" ;;
			paths)  _libsh_list_paths "$recurse" "${filters[@]}" ;;
		esac
	done
}

_libsh_install_usage() {
	builtin printf 'Usage: libsh install [--prefix DIR] [--destdir DIR] [-f|--force] [-n|--dry-run] [all|core|zudio|fob]...\n'
	builtin printf 'Defaults: PREFIX=~/.local (env: PREFIX, DESTDIR), components: all\n'
}

# Return 0 if $1 < $2 (semver / version sort), 1 otherwise
_libsh_ver_lt() {
	[[ "$1" != "$2" ]] && [[ "$(builtin printf '%s\n%s\n' "$1" "$2" | LC_ALL=C command sort -V | command head -n1)" == "$1" ]]
}

_libsh_install() {
	local prefix="${PREFIX:-${HOME:?HOME must be set}/.local}"
	local destdir="${DESTDIR:-}"
	local dry_run=0 force=0
	local -a req_components=()

	while (( $# > 0 )); do
		case "$1" in
			--prefix)
				[[ -n "${2:-}" ]] || { builtin printf 'FATAL: libsh install: --prefix requires a directory\n' >&2; return 1; }
				prefix="$2"; shift 2 ;;
			--prefix=*)
				prefix="${1#*=}"; shift ;;
			--destdir)
				[[ -n "${2:-}" ]] || { builtin printf 'FATAL: libsh install: --destdir requires a directory\n' >&2; return 1; }
				destdir="$2"; shift 2 ;;
			--destdir=*)
				destdir="${1#*=}"; shift ;;
			--force|-f)
				force=1; shift ;;
			--dry-run|-n)
				dry_run=1; shift ;;
			--)
				shift; req_components+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh install: unknown option "%s"\n' "$1" >&2
				return 1 ;;
			*)
				req_components+=("$1"); shift ;;
		esac
	done

	(( ${#req_components[@]} == 0 )) && req_components=("all")

	local want_core=0 want_zudio=0 want_fob=0 comp=""
	for comp in "${req_components[@]}"; do
		case "$comp" in
			all)   want_core=1; want_zudio=1; want_fob=1 ;;
			core)  want_core=1 ;;
			zudio) want_core=1; want_zudio=1 ;;
			fob)   want_core=1; want_fob=1 ;;
			help)  _libsh_install_usage; return 0 ;;
			*)
				builtin printf 'FATAL: libsh install: unknown component "%s" (expected: all, core, zudio, fob)\n' "$comp" >&2
				return 1 ;;
		esac
	done

	local -a resolved_comps=()
	(( want_core ))  && resolved_comps+=("core")
	(( want_zudio )) && resolved_comps+=("zudio")
	(( want_fob ))   && resolved_comps+=("fob")
	local comp_list="${resolved_comps[*]}"

	prefix="${prefix%/}"
	destdir="${destdir%/}"
	local stage_root="${destdir}${prefix}"
	local share_dir="${stage_root}/share/libsh"
	local bin_dir="${stage_root}/bin"
	local manifest="${share_dir}/.libsh-manifest"
	local -a installed_paths=()

	local env_version="unknown"
	if [[ -r "${LIBSH_HOME}/bin/libsh-env" ]]; then
		env_version="$(command sed -n 's/^LIBSH_ENV_VERSION="\([^"]*\)"/\1/p' "${LIBSH_HOME}/bin/libsh-env" | command head -n1)"
		: "${env_version:=unknown}"
	fi

	local disk_libsh_version="$LIBSH_VERSION"
	if [[ -r "${LIBSH_HOME}/libsh.bash" ]]; then
		local parsed_ver=""
		parsed_ver="$(command sed -n 's/^LIBSH_VERSION="\([^"]*\)"/\1/p' "${LIBSH_HOME}/libsh.bash" | command head -n1)"
		[[ -n "$parsed_ver" ]] && disk_libsh_version="$parsed_ver"
	fi

	# Warn and abort if on-disk libsh.bash or libsh-env is newer than active in-memory versions
	if (( ! force )); then
		local stale_core=0 stale_env=0
		if [[ -n "${LIBSH_VERSION:-}" ]] && _libsh_ver_lt "$LIBSH_VERSION" "$disk_libsh_version"; then
			stale_core=1
		fi
		if [[ -n "${LIBSH_ENV_VERSION:-}" && "$env_version" != "unknown" ]] && _libsh_ver_lt "$LIBSH_ENV_VERSION" "$env_version"; then
			stale_env=1
		fi
		if (( stale_core || stale_env )); then
			(( stale_core )) && builtin printf 'WARN:  libsh install: on-disk libsh.bash (%s) is newer than in-memory (%s) (run: libsh reload libsh)\n' \
				"$disk_libsh_version" "$LIBSH_VERSION" >&2
			(( stale_env )) && builtin printf 'WARN:  libsh install: on-disk libsh-env (%s) is newer than in-memory (%s) (run: libsh-env upgrade)\n' \
				"$env_version" "$LIBSH_ENV_VERSION" >&2
			builtin printf 'WARN:  libsh install: aborting install while current shell is stale (use -f|--force to install anyway without reloading)\n' >&2
			return 1
		fi
	fi

	# Read existing manifest metadata before any cleanup or modification
	local old_env_version="" old_version="" old_components="" line=""
	if [[ -r "$manifest" ]]; then
		while IFS= builtin read -r line; do
			[[ "$line" != \#* ]] && break
			case "$line" in
				"# libsh-env: "*)  old_env_version="${line#\# libsh-env: }" ;;
				"# version: "*)    old_version="${line#\# version: }" ;;
				"# components: "*) old_components="${line#\# components: }" ;;
			esac
		done < "$manifest"
	fi

	local env_transition="libsh-env ${env_version}"
	if [[ -n "$old_env_version" && "$old_env_version" != "unknown" && "$env_version" != "unknown" && "$old_env_version" != "$env_version" ]]; then
		env_transition="libsh-env ${old_env_version} -> ${env_version}"
	fi

	local comp_transition="$comp_list"
	if [[ -n "$old_components" && "$old_components" != "$comp_list" ]]; then
		comp_transition="${old_components} -> ${comp_list}"
	fi

	local libsh_transition="LibSH ${disk_libsh_version}"
	if [[ -n "$old_version" && "$old_version" != "$disk_libsh_version" ]]; then
		libsh_transition="LibSH ${old_version} -> ${disk_libsh_version}"
	fi

	local is_downgrade=0 is_upgrade=0
	if [[ -n "$old_version" ]]; then
		if _libsh_ver_lt "$disk_libsh_version" "$old_version"; then
			is_downgrade=1
		elif [[ "$old_version" != "$disk_libsh_version" ]]; then
			is_upgrade=1
		fi
	fi
	if [[ -n "$old_env_version" && "$old_env_version" != "unknown" && "$env_version" != "unknown" ]]; then
		if _libsh_ver_lt "$env_version" "$old_env_version"; then
			is_downgrade=1
		elif [[ "$old_env_version" != "$env_version" ]]; then
			is_upgrade=1
		fi
	fi

	# Determine install transition and enforce --force on downgrades
	local status_prefix=""
	if [[ -z "$old_version" ]]; then
		status_prefix="New install (${env_transition}, ${libsh_transition} [${comp_transition}])."
	elif (( is_downgrade )); then
		if (( ! force )); then
			builtin printf 'FATAL: libsh install: refusing to downgrade (%s, %s) (use -f|--force to override)\n' "$env_transition" "$libsh_transition" >&2
			return 1
		fi
		status_prefix="Downgrading (${env_transition}, ${libsh_transition} [${comp_transition}])."
	elif (( is_upgrade )); then
		status_prefix="Upgrading (${env_transition}, ${libsh_transition} [${comp_transition}])."
	else
		status_prefix="Reinstalling (${env_transition}, ${libsh_transition} [${comp_transition}])."
	fi

	_inst_file() {
		local mode="$1" src="$2" dst="$3"
		if [[ ! -r "$src" ]]; then
			builtin printf 'FATAL: missing source file: %s\n' "$src" >&2
			# Not-found paths (return exitcode 2)
			return 2
		fi
		if (( dry_run )); then
			builtin printf '[dry-run] install -p -Dm%s %s -> %s\n' "$mode" "$src" "$dst"
		else
			command install -p -Dm"$mode" -- "$src" "$dst" || return 1
		fi
		# Record path without DESTDIR prefix so manifest reflects target system paths
		installed_paths+=("${dst#"$destdir"}")
	}

	_inst_tree() {
		local mode="$1" src_dir="$2" dst_dir="$3"
		[[ -d "$src_dir" ]] || return 0
		local -a files=()
		builtin mapfile -d '' -t files < <(command find "$src_dir" -type f \( ! -name '.*' -o -name '.module.bash' -o -name '.module.sh' \) -print0 | LC_ALL=C command sort -z)
		local f="" rel=""
		for f in "${files[@]}"; do
			rel="${f#"$src_dir"/}"
			_inst_file "$mode" "$f" "${dst_dir}/${rel}" || return
		done
	}

	# Clean up any stale files from a previous manifest before installing
	if [[ -f "$manifest" ]] && (( ! dry_run )); then
		local -a uninst_args=("$manifest" --quiet)
		[[ -n "$destdir" ]] && uninst_args+=(--destdir "$destdir")
		_libsh_uninstall "${uninst_args[@]}" || true
	fi

	if (( want_core )); then
		_inst_file 0644 "${LIBSH_HOME}/libsh.bash"     "${share_dir}/libsh.bash"     || return
		_inst_file 0755 "${LIBSH_HOME}/bin/libsh-env"  "${bin_dir}/libsh-env"        || return
		_inst_tree 0644 "${LIBSH_HOME}/lib"            "${share_dir}/lib"            || return
		_inst_tree 0644 "${LIBSH_HOME}/LICENSES"       "${share_dir}/LICENSES"       || return
		_inst_tree 0644 "${LIBSH_HOME}/docs"           "${share_dir}/docs"           || return
		_inst_tree 0644 "${LIBSH_HOME}/etc/templates"  "${share_dir}/etc/templates"  || return
		if [[ -r "${LIBSH_HOME}/etc/libsh.bash-completions" ]]; then
			_inst_file 0644 "${LIBSH_HOME}/etc/libsh.bash-completions" "${share_dir}/etc/libsh.bash-completions" || return
		fi
		if [[ -r "${LIBSH_HOME}/etc/libsh.bashrc" ]]; then
			_inst_file 0644 "${LIBSH_HOME}/etc/libsh.bashrc" "${share_dir}/etc/libsh.bashrc" || return
		fi
		if [[ -r "${LIBSH_HOME}/etc/libsh.bashrc-verbose" ]]; then
			_inst_file 0644 "${LIBSH_HOME}/etc/libsh.bashrc-verbose" "${share_dir}/etc/libsh.bashrc-verbose" || return
		fi
		if [[ -r "${LIBSH_HOME}/etc/scannable-exts.conf" ]]; then
			_inst_file 0644 "${LIBSH_HOME}/etc/scannable-exts.conf" "${share_dir}/etc/scannable-exts.conf" || return
		fi
	fi

	if (( want_zudio )); then
		_inst_file 0755 "${LIBSH_HOME}/bin/zudio" "${bin_dir}/zudio" || return
	fi

	if (( want_fob )); then
		_inst_file 0755 "${LIBSH_HOME}/bin/fob" "${bin_dir}/fob" || return
	fi

	if (( want_zudio || want_fob )); then
		_inst_file 0644 "${LIBSH_HOME}/etc/audio-example-config.yml" "${share_dir}/etc/audio-example-config.yml" || return
	fi

	if (( dry_run )); then
		builtin printf '[dry-run] %s write manifest -> %s (%d files)\n' \
			"$status_prefix" "$manifest" "${#installed_paths[@]}"
	else
		installed_paths+=("${manifest#"$destdir"}")
		{
			builtin printf '# libsh-env: %s\n' "$env_version"
			builtin printf '# version: %s\n' "$disk_libsh_version"
			builtin printf '# components: %s\n' "$comp_list"
			builtin printf '%s\n' "${installed_paths[@]}" | LC_ALL=C command sort -u
		} > "$manifest"
		builtin printf '%s Installed %d files to %s (manifest: %s)\n' \
			"$status_prefix" "${#installed_paths[@]}" "$stage_root" "$manifest"
	fi
}

_libsh_uninstall() {
	local prefix="${PREFIX:-${HOME:?HOME must be set}/.local}"
	local destdir="${DESTDIR:-}"
	local manifest="" quiet=0
	local -a args=()

	while (( $# > 0 )); do
		case "$1" in
			--prefix)
				[[ -n "${2:-}" ]] || { builtin printf 'FATAL: libsh uninstall: --prefix requires a directory\n' >&2; return 1; }
				prefix="$2"; shift 2 ;;
			--prefix=*)
				prefix="${1#*=}"; shift ;;
			--destdir)
				[[ -n "${2:-}" ]] || { builtin printf 'FATAL: libsh uninstall: --destdir requires a directory\n' >&2; return 1; }
				destdir="$2"; shift 2 ;;
			--destdir=*)
				destdir="${1#*=}"; shift ;;
			--quiet|-q)
				quiet=1; shift ;;
			--)
				shift; args+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh uninstall: unknown option "%s"\n' "$1" >&2
				return 1 ;;
			*)
				args+=("$1"); shift ;;
		esac
	done

	if (( ${#args[@]} > 1 )); then
		builtin printf 'Usage: libsh uninstall [--prefix DIR] [--destdir DIR] [/path/to/.libsh-manifest]\n' >&2
		return 1
	fi
	manifest="${args[0]:-}"

	prefix="${prefix%/}"
	destdir="${destdir%/}"
	: "${manifest:=${destdir}${prefix}/share/libsh/.libsh-manifest}"

	if [[ ! -f "$manifest" ]]; then
		builtin printf 'FATAL: libsh uninstall: manifest not found: %s\n' "$manifest" >&2
		# Not-found paths (return exitcode 2)
		return 2
	fi

	local -a entries=()
	builtin mapfile -t entries < <(LC_ALL=C command sort -r "$manifest")

	local entry="" target="" dir="" removed=0
	for entry in "${entries[@]}"; do
		[[ -z "$entry" || "$entry" == \#* ]] && continue
		target="${destdir}${entry}"
		if [[ -e "$target" || -L "$target" ]]; then
			command rm -f -- "$target"
			(( ++removed ))
		fi
		# Prune empty parent directories up to share/libsh or bin
		dir="${target%/*}"
		while [[ "$dir" == "${destdir}${prefix}/share/libsh"* && "$dir" != "${destdir}${prefix}/share" ]]; do
			command rmdir -- "$dir" 2>/dev/null || break
			dir="${dir%/*}"
		done
	done

	(( quiet )) || builtin printf 'Uninstalled %d files using %s\n' "$removed" "$manifest"
}

_libsh_env() {
	builtin printf 'LIBSH_VERSION=%s\n' "${LIBSH_VERSION:-}"
	builtin printf 'LIBSH_DIRTY=%s\n'   "${LIBSH_DIRTY:-0}"
	builtin printf 'LIBSH_HOME=%s\n'    "${LIBSH_HOME:-}"
	builtin printf 'LIBSH_PATH=%s\n'    "${LIBSH_PATH:-}"
}

# Collect winning library (and optional asset) members for a module directory across LIBSH_PATH.
# Usage: _libsh_collect_module_members <out_rels_arr> <out_files_arr> <req> <recurse> <include_private> [single_dir] [include_assets]
_libsh_collect_module_members() {
	local -n _lcmm_rels="$1"
	local -n _lcmm_files="$2"
	local req="$3"
	local recurse="${4:-0}"
	local include_private="${5:-0}"
	local single_dir="${6:-}"
	local include_assets="${7:-0}"

	_lcmm_rels=()
	_lcmm_files=()

	local -a find_opts=(-maxdepth 1)
	(( recurse )) && find_opts=()
	local -a name_filter=(! -name '.*' ! -name '_*')
	(( include_private )) && name_filter=(! -name '.*')
	local -a ext_filter=(-name '*.bash' -o -name '*.sh')
	(( include_assets )) && ext_filter=(-name '*')

	local -a cand_dirs=()
	if [[ -n "$single_dir" ]]; then
		cand_dirs=("${single_dir%/}")
	elif [[ "$req" == /* ]]; then
		cand_dirs=("${req%/}")
	elif [[ -n "${LIBSH_PATH:-}" ]]; then
		local -a search_dirs=()
		local sdir=""
		IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
		for sdir in "${search_dirs[@]}"; do
			[[ -z "$sdir" ]] && continue
			cand_dirs+=("${sdir%/}/${req#/}")
		done
	fi

	local -A seen_key=()
	local cdir="" m="" rel_m="" dedup_key="" canon_m=""
	for cdir in "${cand_dirs[@]}"; do
		[[ -d "$cdir" ]] || continue
		while IFS= builtin read -r -d '' m; do
			rel_m="${m#"$cdir"/}"
			case "$rel_m" in
				*.bash|*.sh) dedup_key="${rel_m%.*}" ;;
				*)           dedup_key="$rel_m" ;;
			esac
			if [[ -z "${seen_key[$dedup_key]:-}" ]]; then
				_libsh_resolve_path canon_m "$m" || continue
				seen_key["$dedup_key"]=1
				_lcmm_rels+=("$rel_m")
				_lcmm_files+=("$canon_m")
			fi
		done < <(
			command find -L "$cdir" "${find_opts[@]}" -type f "${name_filter[@]}" \
				\( "${ext_filter[@]}" \) -print0 | LC_ALL=C command sort -z
		)
	done
}

# Populate local color variables (_lc_name, _lc_loaded, _lc_unloaded, _lc_ver, _lc_dim, _lc_rst)
# for stdout-facing inspection subcommands (doc/info, search, status).
# Reuses core/msg palette if already loaded; otherwise uses built-in ANSI codes when stdout is a TTY.
_libsh_init_colors() {
	_lc_name=""
	_lc_loaded=""
	_lc_unloaded=""
	_lc_ver=""
	_lc_dim=""
	_lc_rst=""

	if [[ "${FORCE_COLOR:-}" != "1" ]]; then
		[[ -n "${NO_COLOR:-}" || ! -t 1 ]] && return 0
	fi

	if [[ -n "${_C_RESET:-}" ]]; then
		_lc_name="${_C_CMD:-}"
		_lc_loaded="${_C_INFO:-}"
		_lc_unloaded="${_C_WARN:-}"
		_lc_ver="${_C_INFO:-}"
		_lc_dim=$'\033[2m'
		_lc_rst="$_C_RESET"
	else
		local is_light=0
		if [[ "${MSG_THEME:-}" == "light" ]]; then
			is_light=1
		elif [[ "${MSG_THEME:-}" != "dark" && -n "${COLORFGBG:-}" ]]; then
			local bg="${COLORFGBG##*;}"
			[[ "$bg" =~ ^[0-9]+$ ]] && (( bg >= 7 )) && is_light=1
		fi
		if (( is_light )); then
			_lc_name=$'\033[36m'
			_lc_loaded=$'\033[34m'
			_lc_unloaded=$'\033[35m'
			_lc_ver=$'\033[34m'
		else
			_lc_name=$'\033[36m'
			_lc_loaded=$'\033[32m'
			_lc_unloaded=$'\033[33m'
			_lc_ver=$'\033[32m'
		fi
		_lc_dim=$'\033[2m'
		_lc_rst=$'\033[0m'
	fi
}

# Print status line (and optional -d / -v metadata + shadows) for one resolved file.
# Uses caller-scoped variables: show_doc, full, include_private, null_sep, and _lc_*.
_libsh_status_one_file() {
	local disp_name="$1" fpath="$2" stem_hint="${3:-$1}"
	if (( null_sep )); then
		builtin printf '%s\0' "$fpath"
		return 0
	fi

	local state_label="not loaded" state_color="$_lc_unloaded"
	if [[ "$fpath" == "${LIBSH_HOME}/libsh.bash" ]] || [[ -n "${_LIBSH_LOADED[$fpath]:-}" ]]; then
		state_label="loaded    "
		state_color="$_lc_loaded"
	elif [[ "$fpath" != *.bash && "$fpath" != *.sh ]]; then
		state_label="asset     "
		state_color="$_lc_dim"
	fi

	_libsh_parse_doc "$fpath" "$full" "$include_private"
	local ver_tag="" req_tag="" doc_tag=""
	[[ -n "$_LIBSH_DOC_VERSION" ]] && ver_tag=" ${_lc_ver}v${_LIBSH_DOC_VERSION}${_lc_rst}"
	[[ -n "${_LIBSH_MIN_VERSIONS[$fpath]:-}" ]] && req_tag=" ${_lc_dim}(requires >= ${_LIBSH_MIN_VERSIONS[$fpath]})${_lc_rst}"
	if (( show_doc )) && [[ -n "$_LIBSH_DOC_BRIEF" ]]; then
		doc_tag="  $_LIBSH_DOC_BRIEF"
	fi

	local pad=""
	if (( ${#disp_name} < 24 )); then
		builtin printf -v pad '%*s' "$(( 24 - ${#disp_name} ))" ""
	fi

	if (( full )); then
		local origin="<direct>"
		local -a search_dirs=() shadows=()
		local sdir="" cand="" ext="" stem_no_ext="${stem_hint%.*}"
		if [[ -n "${LIBSH_PATH:-}" ]]; then
			IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
		fi
		for sdir in "${search_dirs[@]}"; do
			[[ -z "$sdir" ]] && continue
			sdir="${sdir%/}"
			if [[ "$fpath" == "$sdir/"* ]]; then
				origin="$sdir"
				break
			fi
		done
		if [[ "$origin" != "<direct>" && "$stem_no_ext" != /* && "$stem_no_ext" != ./* && "$stem_no_ext" != ../* ]]; then
			local passed_winner=0
			for sdir in "${search_dirs[@]}"; do
				[[ -z "$sdir" ]] && continue
				sdir="${sdir%/}"
				[[ "$sdir" == "$origin" ]] && { passed_winner=1; }
				(( passed_winner )) || continue
				if [[ "$disp_name" == *.* && "$disp_name" != *.bash ]]; then
					cand="${sdir}/${disp_name}"
					if [[ -f "$cand" && -r "$cand" ]]; then
						_libsh_resolve_path cand "$cand" 2>/dev/null || true
						[[ "$cand" != "$fpath" ]] && shadows+=("$cand")
					fi
				else
					for ext in bash sh; do
						cand="${sdir}/${stem_no_ext}.${ext}"
						if [[ -f "$cand" && -r "$cand" ]]; then
							_libsh_resolve_path cand "$cand" 2>/dev/null || true
							[[ "$cand" != "$fpath" ]] && shadows+=("$cand")
						fi
					done
				fi
			done
		fi

		builtin printf '  %s%s%s%s  [%s%s%s]%s%s  %s(%s)  [%s]%s\n' \
			"$_lc_name" "$disp_name" "$_lc_rst" "$pad" \
			"$state_color" "$state_label" "$_lc_rst" \
			"$ver_tag" "$req_tag" \
			"$_lc_dim" "$fpath" "$origin" "$_lc_rst"
		local sh_item=""
		for sh_item in "${shadows[@]}"; do
			builtin printf '    %s(shadows %s)%s\n' "$_lc_dim" "$sh_item" "$_lc_rst"
		done
		[[ -n "$_LIBSH_DOC_BRIEF" ]] && builtin printf '    Brief: %s\n' "$_LIBSH_DOC_BRIEF"
		[[ -n "$_LIBSH_DOC_DESC" ]]  && builtin printf '    Desc:  %s\n' "$_LIBSH_DOC_DESC"
		if (( ${#_LIBSH_DOC_FUNCS[@]} > 0 )); then
			builtin printf '    Funcs: %s\n' "${_LIBSH_DOC_FUNCS[*]}"
		fi
	else
		builtin printf '  %s%s%s%s  [%s%s%s]%s%s%s  %s(%s)%s\n' \
			"$_lc_name" "$disp_name" "$_lc_rst" "$pad" \
			"$state_color" "$state_label" "$_lc_rst" \
			"$ver_tag" "$req_tag" "$doc_tag" \
			"$_lc_dim" "$fpath" "$_lc_rst"
	fi
}

_libsh_status() {
	local show_doc=0 full=0 recurse=0 include_private=0 include_assets=0 null_sep=0
	local -a targets=()

	while (( $# > 0 )); do
		case "$1" in
			-d|--doc)            show_doc=1; shift ;;
			-v|--verbose|--full) full=1; shift ;;
			-r|--recurse)        recurse=1; shift ;;
			-a|--all)            include_private=1; shift ;;
			-A|--assets)         include_assets=1; shift ;;
			-0|--null)           null_sep=1; shift ;;
			--) shift; targets+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh status: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) targets+=("$1"); shift ;;
		esac
	done

	if (( null_sep )); then
		if (( show_doc || full )); then
			builtin printf 'FATAL: libsh status: -0|--null cannot be combined with -d|--doc or -v|--verbose|--full\n' >&2
			return 1
		fi
		if (( ${#targets[@]} == 0 )); then
			builtin printf 'FATAL: libsh status: -0|--null requires at least one target\n' >&2
			return 1
		fi
	fi

	local _lc_name="" _lc_loaded="" _lc_unloaded="" _lc_ver="" _lc_dim="" _lc_rst=""
	_libsh_init_colors

	if (( ${#targets[@]} == 0 )); then
		if (( null_sep )); then
			builtin printf 'FATAL: libsh status -0|--null requires at least one target\n' >&2
			return 1
		fi
		local dirty_val="${LIBSH_DIRTY:-0}" dirty_color=""
		[[ "$dirty_val" == "1" ]] && dirty_color="$_lc_unloaded"
		builtin printf 'LIBSH_VERSION:    %s%s%s\n' "$_lc_ver" "${LIBSH_VERSION:-<unset>}" "$_lc_rst"
		builtin printf 'LIBSH_HOME:       %s\n' "${LIBSH_HOME:-<unset>}"
		builtin printf 'LIBSH_PATH:       %s\n' "${LIBSH_PATH:-<unset>}"
		builtin printf 'LIBSH_MODE:       %s\n' "${LIBSH_MODE:-<not managed by libsh-env>}"
		builtin printf 'LIBSH_DIRTY:      %s%s%s\n' "$dirty_color" "$dirty_val" "$_lc_rst"
		builtin printf 'Loaded libraries: %d\n' "${#_LIBSH_LOAD_ORDER[@]}"
		builtin printf 'Dependency edges: %d\n' "${#_LIBSH_DEPS[@]}"
		(( ${#_LIBSH_MIN_VERSIONS[@]} > 0 )) && builtin printf 'Version reqs:     %d\n' "${#_LIBSH_MIN_VERSIONS[@]}"
		#if [[ -z "${LIBSH_MODE:-}" ]]; then
		#	builtin printf '\nHint: source bin/libsh-env (or etc/libsh.bashrc) in ~/.bashrc for seamless mode switching.\n'
		#fi
		builtin printf '\nHint: run '\''libsh-env status'\'' to inspect persisted environment mode and shell integration.\n'
		return 0
	fi

	local req="" target="" mod_dir="" first=1
	for req in "${targets[@]}"; do
		(( first || null_sep )) || builtin printf '\n'
		first=0

		if [[ "$req" == "libsh" || "$req" == "libsh.bash" ]]; then
			target="${LIBSH_HOME}/libsh.bash"
			if [[ ! -r "$target" ]]; then
				builtin printf 'FATAL: libsh status: cannot locate "%s"\n' "$target" >&2
				return 2
			fi
			_libsh_status_one_file "libsh.bash" "$target" "libsh.bash"
		elif [[ "$req" == ./* || "$req" == ../* ]]; then
			if [[ -d "$req" ]]; then
				mod_dir="$req"
				[[ "$mod_dir" == -* ]] && mod_dir="./$mod_dir"
				mod_dir="$(builtin unset CDPATH; builtin cd -P "$mod_dir" 2>/dev/null && builtin printf '%s' "$PWD")" || return 2
				local -a merged_rels=() merged_files=()
				_libsh_collect_module_members merged_rels merged_files "$req" "$recurse" "$include_private" "$mod_dir" "$include_assets"
				if (( null_sep )); then
					local m=""
					for m in "${merged_files[@]}"; do
						builtin printf '%s\0' "$m"
					done
					continue
				fi

				local disp_mod="${req%/}/"
				local kind_label="libraries"
				(( include_assets )) && kind_label="entries"
				local meta_file="" ver_tag="" req_tag="" mod_brief="" mod_desc=""
				if _libsh_find_module_meta meta_file "${req%/}"; then
					_libsh_parse_doc "$meta_file" "$full" 0
					[[ -n "$_LIBSH_DOC_VERSION" ]] && ver_tag=" ${_lc_ver}v${_LIBSH_DOC_VERSION}${_lc_rst}"
					[[ -n "${_LIBSH_MIN_VERSIONS[$meta_file]:-}" ]] && req_tag=" ${_lc_dim}(requires >= ${_LIBSH_MIN_VERSIONS[$meta_file]})${_lc_rst}"
					mod_brief="$_LIBSH_DOC_BRIEF"
					mod_desc="$_LIBSH_DOC_DESC"
				fi
				builtin printf 'Module %s%s%s%s%s %s(%s/, %d %s)%s:\n' \
					"$_lc_name" "$disp_mod" "$_lc_rst" "$ver_tag" "$req_tag" \
					"$_lc_dim" "${mod_dir%/}" "${#merged_files[@]}" "$kind_label" "$_lc_rst"

				if (( show_doc || full )) && [[ -n "$mod_brief" ]]; then
					builtin printf '  Brief: %s\n' "$mod_brief"
				fi
				if (( full )) && [[ -n "$mod_desc" ]]; then
					builtin printf '  Desc:  %s\n' "$mod_desc"
				fi

				local i=0 rel_m=""
				for (( i = 0; i < ${#merged_files[@]}; i++ )); do
					rel_m="${merged_rels[$i]}"
					_libsh_status_one_file "${req%/}/${rel_m}" "${merged_files[$i]}" "${req%/}/${rel_m%.*}"
				done
			elif [[ "$req" != */ && -r "$req" ]]; then
				_libsh_resolve_path target "$req" || return 2
				_libsh_status_one_file "$req" "$target" "$req"
			elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${req}.bash" ]]; then
				_libsh_resolve_path target "${req}.bash" || return 2
				_libsh_status_one_file "$req" "$target" "$req"
			elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${req}.sh" ]]; then
				_libsh_resolve_path target "${req}.sh" || return 2
				_libsh_status_one_file "$req" "$target" "$req"
			else
				builtin printf 'FATAL: libsh status: cannot locate "%s"\n' "$req" >&2
				return 2
			fi
		elif [[ "$req" != */ ]] && _libsh_find_lib target "$req" 1 && [[ ! -d "$target" ]]; then
			_libsh_status_one_file "$req" "$target" "$req"
		elif _libsh_find_module_dir mod_dir "${req%/}"; then
			local -a merged_rels=() merged_files=()
			local single_dir=""
			[[ "$req" == /* ]] && single_dir="$mod_dir"
			_libsh_collect_module_members merged_rels merged_files "${req%/}" "$recurse" "$include_private" "$single_dir" "$include_assets"
			if (( null_sep )); then
				local m=""
				for m in "${merged_files[@]}"; do
					builtin printf '%s\0' "$m"
				done
				continue
			fi

			local disp_mod="${req%/}/"
			local kind_label="libraries"
			(( include_assets )) && kind_label="entries"
			local meta_file="" ver_tag="" req_tag="" mod_brief="" mod_desc=""
			if _libsh_find_module_meta meta_file "${req%/}"; then
				_libsh_parse_doc "$meta_file" "$full" 0
				[[ -n "$_LIBSH_DOC_VERSION" ]] && ver_tag=" v${_LIBSH_DOC_VERSION}"
				[[ -n "${_LIBSH_MIN_VERSIONS[$meta_file]:-}" ]] && req_tag=" (requires >= ${_LIBSH_MIN_VERSIONS[$meta_file]})"
				mod_brief="$_LIBSH_DOC_BRIEF"
				mod_desc="$_LIBSH_DOC_DESC"
			fi
			builtin printf 'Module %s%s%s (%s/, %d %s):\n' "$disp_mod" "$ver_tag" "$req_tag" "${mod_dir%/}" "${#merged_files[@]}" "$kind_label"

			if (( show_doc || full )) && [[ -n "$mod_brief" ]]; then
				builtin printf '  Brief: %s\n' "$mod_brief"
			fi
			if (( full )) && [[ -n "$mod_desc" ]]; then
				builtin printf '  Desc:  %s\n' "$mod_desc"
			fi

			local i=0 rel_m=""
			for (( i = 0; i < ${#merged_files[@]}; i++ )); do
				rel_m="${merged_rels[$i]}"
				_libsh_status_one_file "${req%/}/${rel_m}" "${merged_files[$i]}" "${req%/}/${rel_m%.*}"
			done
		else
			builtin printf 'FATAL: libsh status: cannot locate "%s" (LIBSH_PATH=%s)\n' \
				"$req" "${LIBSH_PATH:-<unset>}" >&2
			return 2
		fi
	done
}

# Parse module-level (`core/.module.bash` and/or `core/.module.sh`), file-level and (when full=1) function-level shdoc annotations in pure Bash (zero forks).
# Populates nameref or global arrays:
#   _LIBSH_DOC_FILE:        @file value (or basename fallback)
#   _LIBSH_DOC_VERSION:     @version either <FILE>_VERSION or <MOD>_VERSION
#   _LIBSH_DOC_BRIEF:       @brief one-liner
#   _LIBSH_DOC_DESC:        @description block
#   _LIBSH_DOC_EXAMPLE:     @example block
#   _LIBSH_DOC_FUNCS:       ordered list of discovered function names
#   _LIBSH_DOC_FUNC_DESC:   fn -> @description
#   _LIBSH_DOC_FUNC_ARGS:   fn -> newline-separated @arg lines
#   _LIBSH_DOC_FUNC_OUT:    fn -> @stdout / @stderr lines
#   _LIBSH_DOC_FUNC_EXIT:   fn -> newline-separated @exitcode lines
#   _LIBSH_DOC_FUNC_EXAMPLE:   fn -> @example
_libsh_parse_doc() {
	local file="$1"
	local full="${2:-0}"
	local include_private="${3:-0}"

	_LIBSH_DOC_FILE=""
	_LIBSH_DOC_BRIEF=""
	_LIBSH_DOC_DESC=""
	_LIBSH_DOC_EXAMPLE=""
	_LIBSH_DOC_VERSION=""
	_LIBSH_DOC_FUNCS=()
	unset _LIBSH_DOC_FUNC_DESC _LIBSH_DOC_FUNC_ARGS _LIBSH_DOC_FUNC_OUT _LIBSH_DOC_FUNC_EXIT _LIBSH_DOC_FUNC_EXAMPLE
	declare -gA _LIBSH_DOC_FUNC_DESC=()
	declare -gA _LIBSH_DOC_FUNC_ARGS=()
	declare -gA _LIBSH_DOC_FUNC_OUT=()
	declare -gA _LIBSH_DOC_FUNC_EXIT=()
	declare -gA _LIBSH_DOC_FUNC_EXAMPLE=()

	[[ -r "$file" ]] || return 1
	_LIBSH_DOC_FILE="${file##*/}"
	_libsh_is_scannable_text "$file" || return 0

	local is_shell=0
	case "$file" in
		*.bash|*.sh) is_shell=1 ;;
	esac

	local line="" stripped="" rest="" cur_tag=""
	local in_header=1
	local buf_desc="" buf_args="" buf_out="" buf_exit="" buf_ex="" buf_tag=""
	local fn_name=""

	while IFS= builtin read -r line || [[ -n "$line" ]]; do
		# Trim leading whitespace
		stripped="${line#"${line%%[![:space:]]*}"}"

		if [[ "$stripped" == \#* ]]; then
			# Strip leading '#' and at most one optional space
			stripped="${stripped#\#}"
			[[ "$stripped" == " "* ]] && stripped="${stripped# }"

			if (( in_header )); then
				case "$stripped" in
					@file\ *)
						_LIBSH_DOC_FILE="${stripped#@file }"
						cur_tag=""
						;;
					@brief\ *)
						_LIBSH_DOC_BRIEF="${stripped#@brief }"
						cur_tag="brief"
						;;
					@description\ *)
						_LIBSH_DOC_DESC="${stripped#@description }"
						cur_tag="desc"
						;;
					@description)
						cur_tag="desc"
						;;
					@example\ *)
						rest="${stripped#@example }"
						_LIBSH_DOC_EXAMPLE+="${_LIBSH_DOC_EXAMPLE:+$'\n'}${rest}"
						cur_tag="example"
						;;
					@example)
						cur_tag="example"
						;;
					@version\ *)
						_LIBSH_DOC_VERSION="${stripped#@version }"
						cur_tag=""
						;;
					@*)
						cur_tag=""
						;;
					*)
						if [[ "$cur_tag" == "example" ]]; then
							# Strip standard 2-space shdoc example indent if present
							[[ "$stripped" == "  "* ]] && stripped="${stripped#  }"
							if [[ -n "$stripped" || -n "$_LIBSH_DOC_EXAMPLE" ]]; then
								_LIBSH_DOC_EXAMPLE+="${_LIBSH_DOC_EXAMPLE:+$'\n'}${stripped}"
							fi
						else
							stripped="${stripped#"${stripped%%[![:space:]]*}"}"
							if [[ "$cur_tag" == "desc" && -n "$stripped" ]]; then
								_LIBSH_DOC_DESC+="${_LIBSH_DOC_DESC:+ }${stripped}"
							elif [[ "$cur_tag" == "brief" && -n "$stripped" ]]; then
								_LIBSH_DOC_BRIEF+="${_LIBSH_DOC_BRIEF:+ }${stripped}"
							fi
						fi
						;;
				esac
			else
				case "$stripped" in
					@description\ *)
						rest="${stripped#@description }"
						buf_desc+="${buf_desc:+ }${rest}"
						buf_tag="desc"
						;;
					@description)
						buf_tag="desc"
						;;
					@example\ *)
						rest="${stripped#@example }"
						buf_ex+="${buf_ex:+$'\n'}${rest}"
						buf_tag="example"
						;;
					@example)
						buf_tag="example"
						;;
					@arg\ *)
						rest="${stripped#@arg }"
						buf_args+="${buf_args:+$'\n'}${rest}"
						buf_tag="arg"
						;;
					@stdout\ *)
						rest="${stripped#@stdout }"
						buf_out+="${buf_out:+$'\n'}stdout: ${rest}"
						buf_tag="out"
						;;
					@stderr\ *)
						rest="${stripped#@stderr }"
						buf_out+="${buf_out:+$'\n'}stderr: ${rest}"
						buf_tag="out"
						;;
					@exitcode\ *)
						rest="${stripped#@exitcode }"
						buf_exit+="${buf_exit:+$'\n'}${rest}"
						buf_tag="exit"
						;;
					@*)
						buf_tag=""
						;;
					*)
						if [[ "$buf_tag" == "example" ]]; then
							[[ "$stripped" == "  "* ]] && stripped="${stripped#  }"
							if [[ -n "$stripped" || -n "$buf_ex" ]]; then
								buf_ex+="${buf_ex:+$'\n'}${stripped}"
							fi
						else
							stripped="${stripped#"${stripped%%[![:space:]]*}"}"
							if [[ "$buf_tag" == "desc" && -n "$stripped" ]]; then
								buf_desc+="${buf_desc:+ }${stripped}"
							fi
						fi
						;;
				esac
			fi
			continue
		fi

		# Blank line: ends header block if @brief/@description/@example was seen, resets function doc buffer
		if [[ -z "$stripped" ]]; then
			if (( in_header )) && [[ -n "$_LIBSH_DOC_BRIEF" || -n "$_LIBSH_DOC_DESC" || -n "$_LIBSH_DOC_EXAMPLE" ]]; then
				in_header=0
			fi
			buf_desc="" buf_args="" buf_out="" buf_exit="" buf_ex="" buf_tag=""
			continue
		fi

		# Any non-comment, non-blank line exits the file header
		in_header=0

		# Extract @version or <ASSET>_VERSION / <LIB>_VERSION / <MOD>_VERSION
		if [[ -z "$_LIBSH_DOC_VERSION" && "$stripped" =~ ^(readonly[[:space:]]+)?[A-Z][A-Z0-9_]*_VERSION=[\"\']?([^\"\']+)[\"\']? ]]; then
			_LIBSH_DOC_VERSION="${BASH_REMATCH[2]}"
		fi

		if (( is_shell )); then
			# Match function definition: `name() {` or `function name {` or `function name() {`
			fn_name=""
			if [[ "$stripped" =~ ^([a-zA-Z0-9_,-]+)[[:space:]]*\(\) ]]; then
				fn_name="${BASH_REMATCH[1]}"
			elif [[ "$stripped" =~ ^function[[:space:]]+([a-zA-Z0-9_,-]+) ]]; then
				fn_name="${BASH_REMATCH[1]}"
			fi

			if [[ -n "$fn_name" ]]; then
				if (( include_private )) || [[ "$fn_name" != _* ]]; then
					_LIBSH_DOC_FUNCS+=("$fn_name")
					if (( full )); then
						[[ -n "$buf_desc" ]] && _LIBSH_DOC_FUNC_DESC["$fn_name"]="$buf_desc"
						[[ -n "$buf_args" ]] && _LIBSH_DOC_FUNC_ARGS["$fn_name"]="$buf_args"
						[[ -n "$buf_out" ]]  && _LIBSH_DOC_FUNC_OUT["$fn_name"]="$buf_out"
						[[ -n "$buf_exit" ]] && _LIBSH_DOC_FUNC_EXIT["$fn_name"]="$buf_exit"
						[[ -n "$buf_ex" ]]   && _LIBSH_DOC_FUNC_EXAMPLE["$fn_name"]="$buf_ex"
					fi
				fi
			fi
		fi

		buf_desc="" buf_args="" buf_out="" buf_exit="" buf_ex="" buf_tag=""
	done < "$file"

	[[ -z "$_LIBSH_DOC_FILE" ]] && _LIBSH_DOC_FILE="${file##*/}"
	return 0
}

# Search available libraries across LIBSH_PATH respecting shadow precedence.
# Usage: libsh search [-r|--recurse] [-a|--all] [-d|--doc] [-v|--verbose|--full] [-i|--ignore-case] [-0|--null] [query...]
_libsh_search() {
	local recurse=0 include_private=0 include_assets=0 show_doc=0 full=0 ignore_case=0 null_sep=0 regex=0
	local -a queries=()

	while (( $# > 0 )); do
		case "$1" in
			-r|--recurse)        recurse=1; shift ;;
			-a|--all)            include_private=1; shift ;;
			-A|--assets)         include_assets=1; shift ;;
			-f|--fuzzy)          shift ;;  # no-op, for muscle memory
			-d|--doc)            show_doc=1; shift ;;
			-v|--verbose|--full) full=1; shift ;;
			-E|--regex)          regex=1; shift ;;
			-i|--ignore-case)    ignore_case=1; shift ;;
			-0|--null)           null_sep=1; shift ;;
			--) shift; queries+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh search: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) queries+=("$1"); shift ;;
		esac
	done

	if (( null_sep && (show_doc || full) )); then
		builtin printf 'FATAL: libsh search: -0|--null cannot be combined with -d|--doc or -v|--verbose|--full\n' >&2
		return 1
	fi

	if (( regex && ${#queries[@]} > 0 )); then
		local q_chk=""
		for q_chk in "${queries[@]}"; do
			_libsh_validate_regex "$q_chk" || return 1
		done
	fi

	local -a search_dirs=()
	if [[ -n "${LIBSH_PATH:-}" ]]; then
		IFS=':' builtin read -ra search_dirs <<< "$LIBSH_PATH"
	fi

	local -a find_opts=(-mindepth 1 -maxdepth 1)
	local -a dir_filter=(-o -type d)
	if (( recurse )); then
		find_opts=(-mindepth 1)
		dir_filter=()
	fi
	local -a name_filter=(! -name '.*' ! -name '_*')
	(( include_private )) && name_filter=(! -name '.*')
	local -a ext_filter=(-name '*.bash' -o -name '*.sh')
	(( include_assets )) && ext_filter=(-name '*')

	local -A seen_stem=()
	local -A winner_rel=()
	local -A winner_canon=()
	local -A winner_origin=()
	local -A shadows_map=()
	local -a ordered_stems=()

	local had_nocasematch=0
	if (( ignore_case && regex )); then
		builtin shopt -q nocasematch && had_nocasematch=1
		builtin shopt -s nocasematch
	fi

	local search_dir="" file="" rel_path="" rel_stem="" canon="" q="" needle="" matched=0
	for search_dir in "${search_dirs[@]}"; do
		[[ -z "$search_dir" || ! -d "$search_dir" ]] && continue
		search_dir="${search_dir%/}"

		while IFS= builtin read -r -d '' file; do
			rel_path="${file#"$search_dir"/}"
			if [[ -d "$file" ]]; then
				rel_path="${rel_path}/"
				rel_stem="$rel_path"
			else
				case "$rel_path" in
					*.bash|*.sh) rel_stem="${rel_path%.*}" ;;
					*)           rel_stem="$rel_path" ;;
				esac
			fi

			if (( ${#queries[@]} > 0 )); then
				matched=0
				for q in "${queries[@]}"; do
					if (( regex )); then
						[[ "$rel_path" =~ $q ]] && { matched=1; break; }
					elif (( ignore_case )); then
						needle="${q,,}"
						[[ "${rel_path,,}" == *"$needle"* ]] && { matched=1; break; }
					else
						needle="$q"
						[[ "$rel_path" == *"$needle"* ]] && { matched=1; break; }
					fi
				done
				(( matched )) || continue
			fi

			_libsh_resolve_path canon "$file" || continue

			if [[ -z "${seen_stem[$rel_stem]:-}" ]]; then
				seen_stem["$rel_stem"]=1
				winner_rel["$rel_stem"]="$rel_path"
				winner_canon["$rel_stem"]="$canon"
				winner_origin["$rel_stem"]="$search_dir"
				ordered_stems+=("$rel_stem")
			elif [[ "$canon" != "${winner_canon[$rel_stem]}" ]]; then
				shadows_map["$rel_stem"]+="${shadows_map[$rel_stem]:+$'\n'}${canon}"
			fi
		done < <(
			command find -L "$search_dir" "${find_opts[@]}" "${name_filter[@]}" \
				\( \( -type f \( "${ext_filter[@]}" \) \) "${dir_filter[@]}" \) -print0 | LC_ALL=C command sort -z
		)
	done

	(( ignore_case && regex && ! had_nocasematch )) && builtin shopt -u nocasematch

	local has_mod=0 has_lib=0 has_asset=0 t=""
	for rel_stem in "${ordered_stems[@]}"; do
		t="${winner_canon[$rel_stem]}"
		if [[ -d "$t" ]]; then
			has_mod=1
		elif [[ "$t" == *.bash || "$t" == *.sh ]]; then
			has_lib=1
		else
			has_asset=1
		fi
	done

	local kind_label="entries"
	if (( has_mod && ! has_lib && ! has_asset )); then
		kind_label="modules"
	elif (( has_lib && ! has_mod && ! has_asset )); then
		kind_label="libraries"
	fi

	if (( ${#ordered_stems[@]} == 0 )); then
		(( ${#queries[@]} > 0 )) && return 2
		(( null_sep )) || builtin printf 'Available %s (0)\n' "$kind_label"
		return 0
	fi

	if (( null_sep )); then
		for rel_stem in "${ordered_stems[@]}"; do
			builtin printf '%s\0' "${winner_canon[$rel_stem]}"
		done
		return 0
	fi

	local _lc_name="" _lc_loaded="" _lc_unloaded="" _lc_ver="" _lc_dim="" _lc_rst=""
	_libsh_init_colors

	builtin printf 'Available %s (%d):\n' "$kind_label" "${#ordered_stems[@]}"
	local target="" origin="" sh_item="" meta_file="" pad=""
	for rel_stem in "${ordered_stems[@]}"; do
		rel_path="${winner_rel[$rel_stem]}"
		target="${winner_canon[$rel_stem]}"
		origin="${winner_origin[$rel_stem]}"
		pad=""
		if (( ${#rel_path} < 28 )); then
			builtin printf -v pad '%*s' "$(( 28 - ${#rel_path} ))" ""
		fi

		if [[ -f "$target" ]] && (( show_doc || full )); then
			_libsh_parse_doc "$target" "$full" "$include_private"
			if (( full )); then
				builtin printf '  %s%s%s  %s[%s]%s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$_lc_dim" "$origin" "$_lc_rst"
				[[ -n "$_LIBSH_DOC_BRIEF" ]] && builtin printf '    Brief: %s\n' "$_LIBSH_DOC_BRIEF"
				[[ -n "$_LIBSH_DOC_DESC" ]]  && builtin printf '    Desc:  %s\n' "$_LIBSH_DOC_DESC"
				if (( ${#_LIBSH_DOC_FUNCS[@]} > 0 )); then
					builtin printf '    Funcs: %s\n' "${_LIBSH_DOC_FUNCS[*]}"
				fi
			elif [[ -n "$_LIBSH_DOC_BRIEF" ]]; then
				builtin printf '  %s%s%s%s %s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$pad" "$_LIBSH_DOC_BRIEF"
			else
				builtin printf '  %s%s%s\n' "$_lc_name" "$rel_path" "$_lc_rst"
			fi
		elif [[ -d "$target" ]] && (( show_doc || full )); then
			if _libsh_find_module_meta meta_file "${rel_path%/}"; then
				_libsh_parse_doc "$meta_file" "$full" 0
				if (( full )); then
					builtin printf '  %s%s%s  %s[%s]%s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$_lc_dim" "$origin" "$_lc_rst"
					[[ -n "$_LIBSH_DOC_BRIEF" ]] && builtin printf '    Brief: %s\n' "$_LIBSH_DOC_BRIEF"
					[[ -n "$_LIBSH_DOC_DESC" ]]  && builtin printf '    Desc:  %s\n' "$_LIBSH_DOC_DESC"
				elif [[ -n "$_LIBSH_DOC_BRIEF" ]]; then
					builtin printf '  %s%s%s%s %s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$pad" "$_LIBSH_DOC_BRIEF"
				else
					builtin printf '  %s%s%s\n' "$_lc_name" "$rel_path" "$_lc_rst"
				fi
			elif (( full )); then
				builtin printf '  %s%s%s  %s[%s]%s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$_lc_dim" "$origin" "$_lc_rst"
			else
				builtin printf '  %s%s%s\n' "$_lc_name" "$rel_path" "$_lc_rst"
			fi
		elif (( full )); then
			builtin printf '  %s%s%s  %s[%s]%s\n' "$_lc_name" "$rel_path" "$_lc_rst" "$_lc_dim" "$origin" "$_lc_rst"
		else
			builtin printf '  %s%s%s\n' "$_lc_name" "$rel_path" "$_lc_rst"
		fi

		if (( full )) && [[ -n "${shadows_map[$rel_stem]:-}" ]]; then
			while IFS= builtin read -r sh_item; do
				builtin printf '    %s(shadows %s)%s\n' "$_lc_dim" "$sh_item" "$_lc_rst"
			done <<< "${shadows_map[$rel_stem]}"
		fi
	done
}

# Print module or library metadata and shdoc documentation.
# Usage: libsh doc|info [-r|--recurse] [-v|--verbose|--full] [-a|--all] [--rel] <module_or_lib_or_file>
_libsh_info() {
	local recurse=0 full=0 include_private=0 include_assets=0 rel=0 null_sep=0
	local -a args=()

	while (( $# > 0 )); do
		case "$1" in
			-r|--recurse)        recurse=1; shift ;;
			-v|--verbose|--full) full=1; shift ;;
			-a|--all)            include_private=1; shift ;;
			-A|--assets)         include_assets=1; shift ;;
			-0|--null)           null_sep=1; shift ;;
			--rel)               rel=1; shift ;;
			--) shift; args+=("$@"); break ;;
			-*)
				builtin printf 'FATAL: libsh info: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*) args+=("$1"); shift ;;
		esac
	done

	if (( null_sep && (full) )); then
		builtin printf 'FATAL: libsh info: -0|--null cannot be combined with -v|--verbose|--full\n' >&2
		return 1
	fi

	if [[ ${#args[@]} -ne 1 || -z "${args[0]:-}" ]]; then
		builtin printf 'Usage: libsh doc|info [-r|--recurse] [-v|--verbose|--full] [-a|--all] [--rel] <module_or_lib_or_file>\n' >&2
		return 1
	fi

	local req="${args[0]}"
	local target="" is_dir=0 caller_file=""

	if (( rel )); then
		local bash_source=""
		_libsh_caller bash_source
		if [[ "$bash_source" == "<main>" ]]; then
			builtin printf 'FATAL: libsh info --rel cannot be used from an interactive shell.\n' >&2
			return 1
		fi
		_libsh_resolve_path caller_file "$bash_source" || return
		local base="${caller_file%/*}/${req}"
		if [[ -d "$base" ]]; then
			target="$base"
			is_dir=1
		elif [[ "$req" != */ && -r "$base" ]]; then
			_libsh_resolve_path target "$base" || return
		elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${base}.bash" ]]; then
			_libsh_resolve_path target "${base}.bash" || return
		elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${base}.sh" ]]; then
			_libsh_resolve_path target "${base}.sh" || return
		else
			builtin printf 'FATAL: libsh info: cannot locate "%s"\n' "$req" >&2
			return 2
		fi
	elif [[ "$req" == "libsh" || "$req" == "libsh.bash" ]]; then
		target="${LIBSH_HOME}/libsh.bash"
		if [[ ! -r "$target" ]]; then
			builtin printf 'FATAL: libsh info: cannot locate "%s"\n' "$target" >&2
			return 2
		fi
	elif [[ "$req" == ./* || "$req" == ../* ]]; then
		if [[ -d "$req" ]]; then
			target="$req"
			[[ "$target" == -* ]] && target="./$target"
			target="$(builtin unset CDPATH; builtin cd -P "$target" 2>/dev/null && builtin printf '%s' "$PWD")" || return 2
			is_dir=1
		elif [[ "$req" != */ && -r "$req" ]]; then
			_libsh_resolve_path target "$req" || return 2
		elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${req}.bash" ]]; then
			_libsh_resolve_path target "${req}.bash" || return 2
		elif [[ "$req" != */ && "${req##*/}" != *.* && -r "${req}.sh" ]]; then
			_libsh_resolve_path target "${req}.sh" || return 2
		else
			builtin printf 'FATAL: libsh info: cannot locate "%s"\n' "$req" >&2
			return 2
		fi
	elif [[ "$req" != */ ]] && _libsh_find_lib target "$req" 1 && [[ ! -d "$target" ]]; then
		is_dir=0
	elif _libsh_find_module_dir target "${req%/}"; then
		is_dir=1
	else
		builtin printf 'FATAL: libsh info: cannot locate "%s" (LIBSH_PATH=%s)\n' \
			"$req" "${LIBSH_PATH:-<unset>}" >&2
		return 2
	fi

	local _lc_name="" _lc_loaded="" _lc_unloaded="" _lc_ver="" _lc_dim="" _lc_rst=""
	_libsh_init_colors

	if (( is_dir )); then
		local single_dir="" meta_file=""
		(( rel )) || [[ "$req" == /* || "$req" == ./* || "$req" == ../* ]] && single_dir="$target"

		local ver_tag="" mod_brief="" mod_desc=""
		if _libsh_find_module_meta meta_file "${req%/}" "$single_dir"; then
			_libsh_parse_doc "$meta_file" "$full" 0
			[[ -n "$_LIBSH_DOC_VERSION" ]] && ver_tag=" ${_lc_ver}(v${_LIBSH_DOC_VERSION})${_lc_rst}"
			mod_brief="$_LIBSH_DOC_BRIEF"
			mod_desc="$_LIBSH_DOC_DESC"
		fi

		builtin printf 'Module: %s%s/%s%s\n' "$_lc_name" "${req%/}" "$_lc_rst" "$ver_tag"
		builtin printf 'Path:   %s%s/%s\n' "$_lc_dim" "${target%/}" "$_lc_rst"
		[[ -n "$mod_brief" ]] && builtin printf 'Brief:  %s\n' "$mod_brief"
		if (( full )) && [[ -n "$mod_desc" ]]; then
			builtin printf 'Desc:   %s\n' "$mod_desc"
		fi

		local -a merged_rels=() merged_files=()
		_libsh_collect_module_members merged_rels merged_files "${req%/}" "$recurse" "$include_private" "$single_dir" "$include_assets"

		if (( null_sep )); then
			local m=""
			for m in "${merged_files[@]}"; do
				builtin printf '%s\0' "$m"
			done
			return 0
		fi

		local kind_label="libraries"
		(( include_assets )) && kind_label="entries"
		builtin printf 'Members (%d %s):\n' "${#merged_files[@]}" "$kind_label"
		local i=0 rel_m="" fpath="" pad=""
		for (( i = 0; i < ${#merged_files[@]}; i++ )); do
			rel_m="${merged_rels[$i]}"
			fpath="${merged_files[$i]}"
			_libsh_parse_doc "$fpath" "$full" "$include_private"
			pad=""
			if (( ${#rel_m} < 28 )); then
				builtin printf -v pad '%*s' "$(( 28 - ${#rel_m} ))" ""
			fi
			if [[ -n "$_LIBSH_DOC_BRIEF" ]]; then
				builtin printf '  %s%s%s%s %s\n' "$_lc_name" "$rel_m" "$_lc_rst" "$pad" "$_LIBSH_DOC_BRIEF"
			else
				builtin printf '  %s%s%s\n' "$_lc_name" "$rel_m" "$_lc_rst"
			fi
			if (( full )); then
				[[ -n "$_LIBSH_DOC_DESC" ]] && builtin printf 'Desc:   %s\n' "$_LIBSH_DOC_DESC"
				if (( ${#_LIBSH_DOC_FUNCS[@]} > 0 )); then
					builtin printf '    Funcs: %s\n' "${_LIBSH_DOC_FUNCS[*]}"
				fi
				if [[ -n "$_LIBSH_DOC_EXAMPLE" ]]; then
					builtin printf 'Example:\n'
					local ex_line=""
					while IFS= builtin read -r ex_line; do
						builtin printf '  %s\n' "$ex_line"
					done <<< "$_LIBSH_DOC_EXAMPLE"
				fi
			fi
		done
		return 0
	fi

	_libsh_parse_doc "$target" "$full" "$include_private"

	local state="not loaded" state_color="$_lc_unloaded"
	if [[ "$target" != *.bash && "$target" != *.sh ]]; then
		state="asset"
		state_color="$_lc_dim"
	elif [[ "$target" == "${LIBSH_HOME}/libsh.bash" ]] || [[ -n "${_LIBSH_LOADED[$target]:-}" ]]; then
		state="loaded"
		state_color="$_lc_loaded"
	fi
	local ver_tag=""
	[[ -n "$_LIBSH_DOC_VERSION" ]] && ver_tag=" ${_lc_ver}(v${_LIBSH_DOC_VERSION})${_lc_rst}"
	builtin printf 'Path:   %s (%s%s%s)\n' "$target" "$state_color" "$state" "$_lc_rst"
	builtin printf 'File:   %s%s%s%s\n' "$_lc_name" "$_LIBSH_DOC_FILE" "$_lc_rst" "$ver_tag"
	[[ -n "$_LIBSH_DOC_BRIEF" ]] && builtin printf 'Brief:  %s\n' "$_LIBSH_DOC_BRIEF"
	if (( full )); then
		[[ -n "$_LIBSH_DOC_DESC" ]] && builtin printf 'Desc:   %s\n' "$_LIBSH_DOC_DESC"
		if [[ -n "$_LIBSH_DOC_EXAMPLE" ]]; then
			builtin printf 'Example:\n'
			local ex_line=""
			while IFS= builtin read -r ex_line; do
				builtin printf '  %s\n' "$ex_line"
			done <<< "$_LIBSH_DOC_EXAMPLE"
		fi
	fi

	if (( ${#_LIBSH_DOC_FUNCS[@]} > 0 )); then
		if (( ! full )); then
			builtin printf 'Funcs:  %s\n' "${_LIBSH_DOC_FUNCS[*]}"
		else
			builtin printf 'Functions:\n'
			local fn="" item=""
			for fn in "${_LIBSH_DOC_FUNCS[@]}"; do
				builtin printf '  %s%s()%s\n' "$_lc_name" "$fn" "$_lc_rst"
				[[ -n "${_LIBSH_DOC_FUNC_DESC[$fn]:-}" ]] && builtin printf '    %s\n' "${_LIBSH_DOC_FUNC_DESC[$fn]}"
				if [[ -n "${_LIBSH_DOC_FUNC_ARGS[$fn]:-}" ]]; then
					while IFS= builtin read -r item; do
						builtin printf '    arg:  %s\n' "$item"
					done <<< "${_LIBSH_DOC_FUNC_ARGS[$fn]}"
				fi
				if [[ -n "${_LIBSH_DOC_FUNC_OUT[$fn]:-}" ]]; then
					while IFS= builtin read -r item; do
						builtin printf '    out:  %s\n' "$item"
					done <<< "${_LIBSH_DOC_FUNC_OUT[$fn]}"
				fi
				#if [[ -n "${_LIBSH_DOC_FUNC_ERR[$fn]:-}" ]]; then
				#	while IFS= builtin read -r item; do
				#		builtin printf '    err:  %s\n' "$item"
				#	done <<< "${_LIBSH_DOC_FUNC_ERR[$fn]}"
				#fi
				if [[ -n "${_LIBSH_DOC_FUNC_EXIT[$fn]:-}" ]]; then
					while IFS= builtin read -r item; do
						builtin printf '    exit: %s\n' "$item"
					done <<< "${_LIBSH_DOC_FUNC_EXIT[$fn]}"
				fi
				if [[ -n "${_LIBSH_DOC_FUNC_EXAMPLE[$fn]:-}" ]]; then
					builtin printf '    example:\n'
					while IFS= builtin read -r item; do
						builtin printf '      %s\n' "$item"
					done <<< "${_LIBSH_DOC_FUNC_EXAMPLE[$fn]}"
				fi
			done
		fi
	fi
	return 0
}

# Return 0 if `help`, `-h`, or `--help` appears anywhere before `--`.
_libsh_has_help() {
	local arg=""
	for arg in "$@"; do
		[[ "$arg" == "--" ]] && return 1
		case "$arg" in
			help|-h|--help) return 0 ;;
		esac
	done
	return 1
}

# Print detailed help for a specific subcommand to stdout.
_libsh_subcmd_help() {
	case "${1:-}" in
		.|source)
			builtin printf '%s\n' \
				"Usage: libsh source|. [-r|--recurse] [--rel] [-o|--optional|--if-exists] <library_or_module>..." \
				"" \
				"Load one or more libraries (.bash -> .sh fallback) or modules (dirs)." \
				"" \
				"Options:" \
				"  -r, --recurse                Recursively load all libraries under a module directory" \
				"      --rel                    Resolve target relative to the calling file's directory" \
				"  -o, --optional, --if-exists  Skip missing targets cleanly (still fails on load errors)" \
				"  -h, --help, help             Show this subcommand help"
			;;
		locate)
			builtin printf '%s\n' \
				"Usage: libsh locate [-r|--recurse] [--rel] [-f|--fuzzy] [-E|--regex] [-i|--ignore-case] [-0|--null] <asset_or_module_or_lib>" \
				"" \
				"Resolve the canonical physical path of an asset, module, or library across LIBSH_PATH." \
				"" \
				"Options:" \
				"  -r, --recurse       Search subdirectories recursively (flat by default)" \
				"      --rel           Resolve target relative to the calling file's directory" \
				"  -f, --fuzzy         Match substring against relative paths across LIBSH_PATH" \
				"  -i, --ignore-case   Case-insensitive matching (with -f|--fuzzy)" \
				"  -E, --regex         Match queries as POSIX extended regular expressions" \
				"  -0, --null          Emit NUL-delimited paths (compatible with xargs -0)" \
				"  -h, --help, help    Show this subcommand help"
			;;
		search)
			builtin printf '%s\n' \
				"Usage: libsh search [-r|--recurse] [-a|--all] [-A|--assets] [-d|--doc] [-v|--verbose|--full] [-E|--regex] [-i|--ignore-case] [-0|--null] [query...]" \
				"" \
				"Browse available libraries (and top-level modules in flat mode) across LIBSH_PATH respecting shadow precedence." \
				"" \
				"Options:" \
				"  -r, --recurse          Search subdirectories recursively (flat by default)" \
				"  -a, --all              Include private underscore-prefixed (_*) files and directories" \
				"  -A, --assets           Include non-shell assets alongside libraries" \
				"  -d, --doc              Show @brief summary line for each library or allow-listed text asset" \
				"  -v, --verbose, --full  Show LIBSH_PATH origin, shadowed files, @description, and functions" \
				"  -E, --regex            Match queries as POSIX extended regular expressions" \
				"  -i, --ignore-case      Case-insensitive substring or regex matching" \
				"  -0, --null             Emit NUL-delimited canonical paths" \
				"  -h, --help, help       Show this subcommand help"
			;;
		doc|info)
			builtin printf '%s\n' \
				"Usage: libsh doc|info [-r|--recurse] [-v|--verbose|--full] [-a|--all] [-A|--assets] [-0|--null] [--rel] <module_or_lib_or_asset>" \
				"" \
				"Print zero-fork shdoc metadata, load/asset state, and function signatures." \
				"" \
				"Options:" \
				"  -r, --recurse          Include nested subdirectories when inspecting a module directory" \
				"  -v, --verbose, --full  Expand @description and function signatures/listings" \
				"  -a, --all              Include private underscore-prefixed (_*) functions/files" \
				"  -A, --assets           Include non-shell assets when inspecting a module directory" \
				"  -0, --null             Emit NUL-delimited canonical file/member paths" \
				"      --rel              Resolve target relative to the calling file's directory" \
				"  -h, --help, help       Show this subcommand help"
			;;
		status)
			builtin printf '%s\n' \
				"Usage: libsh status [-d|--doc] [-v|--verbose|--full] [-r|--recurse] [-a|--all] [-A|--assets] [-0|--null] [library_or_module_or_asset...]" \
				"" \
				"Print LIBSH_* runtime summary, or inspect specific libraries/modules/assets (merged across LIBSH_PATH)." \
				"" \
				"Options:" \
				"  -d, --doc              Show @brief summary line for each target" \
				"  -v, --verbose, --full  Show LIBSH_PATH origin, shadowed files, @description, and public functions" \
				"  -r, --recurse          Include nested modules when inspecting a directory" \
				"  -a, --all              Include private underscore-prefixed (_*) files and functions" \
				"  -A, --assets           Include non-shell assets when inspecting a module directory" \
				"  -0, --null             Emit NUL-delimited canonical file/member paths" \
				"  -h, --help, help       Show this subcommand help"
			;;
		list|ls)
			builtin printf '%s\n' \
				"Usage: libsh list|ls [-r|--recurse] [-d|--doc] [-v|--verbose|--full] [-0|--null] <.|sourced|loaded|tree|paths|all>... [prefix...]" \
				"" \
				"Inspect loaded libraries, dependency edges, and LIBSH_PATH origins/shadows." \
				"" \
				"Subcommands:" \
				"  .|sourced|loaded  Loaded libraries in chronological load order" \
				"  paths             LIBSH_PATH search order, origins, and shadowed overrides" \
				"  tree              Dependency graph edges (caller -> target)" \
				"  all               Show loaded, paths, and tree sections" \
				"" \
				"Options:" \
				"  -r, --recurse          Include nested modules (>1 level deep)" \
				"  -d, --doc              Show @brief summary line for each loaded library" \
				"  -v, --verbose, --full  Expand @description and public function names" \
				"  -0, --null             Emit NUL-delimited paths (loaded only)" \
				"  -h, --help, help       Show this subcommand help"
			;;
		guard)
			builtin printf '%s\n' \
				"Usage: libsh guard" \
				"" \
				"Zero-fork include guard placed at the top of library files:" \
				"  libsh guard && return 0" \
				"" \
				"Exit Codes:" \
				"  0  Library already included (caller should return 0)" \
				"  1  First load (guard recorded; caller should proceed)"
			;;
		reload)
			builtin printf '%s\n' \
				"Usage: libsh reload <--core | libsh | <library_name_or_path> | --all>" \
				"" \
				"Hot-reload libsh.bash core, a single library, or all loaded libraries (sets LIBSH_DIRTY=1)." \
				"" \
				"Options:" \
				"      --core          Reload libsh.bash core in-place (same as 'libsh reload libsh')" \
				"      --all           Reload core followed by every loaded library in load order" \
				"  -h, --help, help    Show this subcommand help"
			;;
		install)
			builtin printf '%s\n' \
				"Usage: libsh install [--prefix DIR] [--destdir DIR] [-f|--force] [-n|--dry-run] [all|core|zudio|fob]..." \
				"" \
				"Install LibSH components (default: all) into PREFIX (default: ~/.local) with manifest tracking." \
				"" \
				"Options:" \
				"      --prefix DIR    Target installation prefix (env: PREFIX, default: ~/.local)" \
				"      --destdir DIR   Staging root prepended to PREFIX (env: DESTDIR)" \
				"  -f, --force         Allow downgrading over a newer installed version" \
				"  -n, --dry-run       Preview install actions without modifying files" \
				"  -h, --help, help    Show this subcommand help"
			;;
		uninstall)
			builtin printf '%s\n' \
				"Usage: libsh uninstall [--prefix DIR] [--destdir DIR] [-q|--quiet] [/path/to/.libsh-manifest]" \
				"" \
				"Remove installed files recorded in .libsh-manifest and prune empty directories." \
				"" \
				"Options:" \
				"      --prefix DIR    Target installation prefix (env: PREFIX, default: ~/.local)" \
				"      --destdir DIR   Staging root prepended to PREFIX (env: DESTDIR)" \
				"  -q, --quiet         Suppress summary output" \
				"  -h, --help, help    Show this subcommand help"
			;;
		env)
			builtin printf '%s\n' \
				"Usage: libsh env" \
				"" \
				"Print machine-readable LIBSH_VERSION, LIBSH_DIRTY, LIBSH_HOME, and LIBSH_PATH KEY=VALUE lines."
			;;
		help|man)
			builtin printf '%s\n' \
				"Usage: libsh help [-v|--verbose] [subcommand]" \
				"       libsh man [subcommand]" \
				"" \
				"Print the grouped command overview ('help'), subcommand reference ('help <cmd>' / 'man <cmd>')," \
				"or the complete built-in manual ('help -v' / 'man', paged via \$PAGER on a TTY)." \
				"" \
				"Options:" \
				"  -v, --verbose, --full  Print the complete manual across all subcommands" \
				"  -h                     Print concise 2-line usage banner"
			;;
		version|min-version)
			builtin printf '%s\n' \
				"Usage: libsh version [--min <min_version>] [library_or_module_or_asset]" \
				"       libsh version --reqs" \
				"       libsh min-version <min_version> [library_or_module_or_asset]" \
				"" \
				"Print \$LIBSH_VERSION (or a library, module, or asset's @version / *_VERSION)," \
				"assert >= <min_version>, or list recorded --min version constraints." \
				"" \
				"Options:" \
				"      --min <ver>     Exit 0 if version >= <ver> (recording requirement), else FATAL and exit 1" \
				"      --reqs          Print all recorded --min version requirements" \
				"  -h, --help, help    Show this subcommand help"
			;;
		*)
			_libsh_usage
			;;
	esac
}

_libsh_help() {
	local verbose=0
	local -a args=()
	while (( $# > 0 )); do
		case "$1" in
			-v|--verbose|--full|--all|-a) verbose=1; shift ;;
			-h|--help|help) shift ;;
			--) shift; args+=("$@"); break ;;
			*) args+=("$1"); shift ;;
		esac
	done

	# Specific subcommand requested: `libsh help <subcmd>` or `libsh man <subcmd>`
	if (( ${#args[@]} > 0 )); then
		_libsh_subcmd_help "${args[0]}"
		return 0
	fi

	# Concise grouped overview (`libsh help` / `libsh --help`)
	if (( ! verbose )); then
		builtin printf '%s\n' \
			"libsh ${LIBSH_VERSION} (GNU Bash ${BASH_VERSION}) — Zero-fork library/module loader & introspector" \
			"" \
			"Usage: libsh <command> [options...] [args...]   (aliases: ',' for 'libsh', '.' for 'source')" \
			"" \
			"Loading & Guards:" \
			"  source, .     Load libraries (.bash -> .sh) or module directories (-r, --rel, -o)" \
			"  guard         Zero-fork include guard at top of libraries (libsh guard && return 0)" \
			"  reload        Hot-reload core (--core|libsh), a library, or --all (sets LIBSH_DIRTY=1)" \
			"" \
			"Discovery & Introspection:" \
			"  locate        Resolve canonical path of an asset, module, or library (-r, --rel, -f, -E, -i, -0)" \
			"  search        Browse available libraries & top-level modules across LIBSH_PATH (-r, -a, -d, -v, -E, -i, -0)" \
			"  doc, info     Print shdoc metadata, load/asset state, and function signatures (-r, -v, -a, --rel)" \
			"  list, ls      Inspect loaded libraries (.), origins/shadows (paths), or edges (tree) (-r, -d, -v, -0)" \
			"  status        Print LIBSH_* summary, or inspect specific libraries/modules/assets (-d, -v, -r)" \
			"" \
			"Environment & Installation:" \
			"  env           Print LIBSH_VERSION, LIBSH_DIRTY, LIBSH_HOME, and LIBSH_PATH KEY=VALUE lines" \
			"  version       Print \$LIBSH_VERSION (or a library, module, or asset's version), assert and record a minimum" \
			"                  required version (libsh version --min <ver> [target] / libsh min-version <ver> [target])," \
			"                  or list recorded requirements (--reqs)" \
			"  install       Install components (all|core|zudio|fob) into PREFIX with manifest tracking" \
			"  uninstall     Remove installed files recorded in .libsh-manifest" \
			"  help, man     Show this overview, subcommand help ('help <cmd>'), or full manual ('help -v' / 'man')" \
			"" \
			"Tips: Options are position-independent before '--'." \
			"      Run 'libsh help <command>' (or '<command> -h') for details, 'libsh man' for full manual."
		return 0
	fi

	# Full manual (`libsh help -v` / `libsh man`)
	_libsh_emit_manual() {
		builtin printf 'LIBSH(1) — LibSH %s Manual (GNU Bash %s)\n\n' "$LIBSH_VERSION" "$BASH_VERSION"
		builtin printf '%s\n' \
			"TERMINOLOGY" \
			"  library   A single .bash or .sh file (e.g. core/msg)." \
			"  module    A directory of libraries (e.g. core, audio)." \
			"  asset     Any file or directory in LIBSH_PATH (e.g. audio/fob-bridge.py)." \
			"" \
			"SUBCOMMANDS"
		local cmd=""
		for cmd in source locate search doc list status guard reload install uninstall env version; do
			builtin printf '\n------------------------------------------------------------------------\n'
			_libsh_subcmd_help "$cmd"
		done
		builtin printf '\n------------------------------------------------------------------------\n'
		builtin printf '%s\n' \
			"EXIT CODES" \
			"  0  Success (including help, version, and -o|--optional skipped targets)" \
			"  1  Invalid usage, unknown option/subcommand, interactive --rel, or downgrade refusal" \
			"  2  Requested library, module, asset, search query, core file, or manifest not found" \
			"  3  Circular dependency detected while sourcing libraries" \
			"  4  Sourced library exited or returned non-zero during load"
	}

	if [[ -t 1 ]]; then
		local pager_cmd="${PAGER:-less -R}"
		# shellcheck disable=SC2086
		_libsh_emit_manual | command $pager_cmd
	else
		_libsh_emit_manual
	fi
}

_libsh_usage() {
	builtin printf 'libsh %s (GNU Bash %s)\n' "$LIBSH_VERSION" "$BASH_VERSION"
	builtin printf 'Usage: libsh <.|source|guard|locate|reload|ls|list|search|status|env|doc|info|install|uninstall|version|man|help> [args...]\n'
}

_libsh_version() {
	local has_min=0 show_reqs=0
	local -a args=()

	while (( $# > 0 )); do
		case "$1" in
			--min)
				has_min=1
				shift
				;;
			--min=*)
				has_min=1
				args=("${1#*=}" "${args[@]}")
				shift
				;;
			--reqs)
				show_reqs=1
				shift
				;;
			--)
				shift
				args+=("$@")
				break
				;;
			-*)
				builtin printf 'FATAL: libsh version: unknown option "%s"\n' "$1" >&2
				return 1
				;;
			*)
				args+=("$1")
				shift
				;;
		esac
	done

	if (( show_reqs )); then
		if (( has_min || ${#args[@]} > 0 )); then
			builtin printf 'FATAL: libsh version: --reqs cannot be combined with --min or target arguments\n' >&2
			return 1
		fi
		builtin printf 'Declared minimum versions (%d):\n' "${#_LIBSH_MIN_VERSIONS[@]}"
		local k=""
		for k in "${!_LIBSH_MIN_VERSIONS[@]}"; do
			builtin printf '  %s >= %s\n' "$k" "${_LIBSH_MIN_VERSIONS[$k]}"
		done | LC_ALL=C command sort
		return 0
	fi

	local min_ver="" req=""
	if (( has_min )); then
		if [[ -z "${args[0]:-}" || ${#args[@]} -gt 2 ]]; then
			builtin printf 'Usage: libsh version [--min <min_version>] [library_or_module_or_asset]\n' >&2
			return 1
		fi
		min_ver="${args[0]}"
		req="${args[1]:-}"
	else
		if (( ${#args[@]} > 1 )); then
			builtin printf 'Usage: libsh version [--min <min_version>] [library_or_module_or_asset]\n' >&2
			return 1
		fi
		req="${args[0]:-}"
	fi

	local label="LibSH" actual_ver="$LIBSH_VERSION" target="${LIBSH_HOME}/libsh.bash"

	if [[ -n "$req" && "$req" != "libsh" && "$req" != "libsh.bash" ]]; then
		local mod_dir="" meta_file="" is_mod=0
		target=""

		if [[ "$req" == */ ]]; then
			if ! _libsh_find_module_dir mod_dir "${req%/}"; then
				builtin printf 'FATAL: libsh version: cannot locate module "%s" (LIBSH_PATH=%s)\n' \
					"$req" "${LIBSH_PATH:-<unset>}" >&2
				return 2
			fi
			is_mod=1
		elif [[ "$req" == ./* || "$req" == ../* ]]; then
			if [[ -d "$req" ]]; then
				mod_dir="$req"
				[[ "$mod_dir" == -* ]] && mod_dir="./$mod_dir"
				mod_dir="$(builtin unset CDPATH; builtin cd -P "$mod_dir" 2>/dev/null && builtin printf '%s' "$PWD")" || return 2
				is_mod=1
			elif [[ -f "$req" && -r "$req" ]]; then
				_libsh_resolve_path target "$req" || return 2
			elif [[ "${req##*/}" != *.* && -f "${req}.bash" && -r "${req}.bash" ]]; then
				_libsh_resolve_path target "${req}.bash" || return 2
			elif [[ "${req##*/}" != *.* && -f "${req}.sh" && -r "${req}.sh" ]]; then
				_libsh_resolve_path target "${req}.sh" || return 2
			else
				builtin printf 'FATAL: libsh version: cannot locate "%s"\n' "$req" >&2
				return 2
			fi
		elif _libsh_find_lib target "$req" 1; then
			is_mod=0
		elif _libsh_find_module_dir mod_dir "$req"; then
			is_mod=1
		else
			builtin printf 'FATAL: libsh version: cannot locate "%s" (LIBSH_PATH=%s)\n' \
				"$req" "${LIBSH_PATH:-<unset>}" >&2
			return 2
		fi

		if (( is_mod )); then
			local single_dir=""
			[[ "$req" == /* || "$req" == ./* || "$req" == ../* ]] && single_dir="$mod_dir"
			if ! _libsh_find_module_meta meta_file "${req%/}" "$single_dir"; then
				builtin printf 'FATAL: libsh version: module "%s" has no .module.bash or .module.sh metadata (%s)\n' \
					"$req" "$mod_dir" >&2
				return 1
			fi
			target="$meta_file"
		fi

		_libsh_parse_doc "$target" 0 0
		label="$req"
		actual_ver="$_LIBSH_DOC_VERSION"
		if [[ -z "$actual_ver" ]]; then
			builtin printf 'FATAL: libsh version: "%s" does not declare @version or <LIB|MOD|ASSET>_VERSION (%s)\n' \
				"$req" "$target" >&2
			return 1
		fi
	fi

	if [[ -z "$min_ver" ]]; then
		builtin printf '%s\n' "$actual_ver"
		return 0
	fi

	if [[ "$actual_ver" != "$min_ver" ]] && _libsh_ver_lt "$actual_ver" "$min_ver"; then
		builtin printf 'FATAL: libsh: requires %s >= %s (found: %s at %s)\n' \
			"$label" "$min_ver" "$actual_ver" "$target" >&2
		return 1
	fi

	local prev_min="${_LIBSH_MIN_VERSIONS[$target]:-}"
	if [[ -z "$prev_min" ]] || _libsh_ver_lt "$prev_min" "$min_ver"; then
		_LIBSH_MIN_VERSIONS["$target"]="$min_ver"
	fi
	return 0
}

# @description Core LibSH library and module loader, asset locator, dependency manager, introspector, and installer dispatcher.
#   All subcommand flags are position-independent (accepted before or after positional arguments
#   up to `--`). Also exposed via the zero-friction `,` alias for `libsh` and `.` alias for
#   `source` (e.g., `, . core/msg` is identical to `libsh source core/msg`).
#
#   | Subcommand | Options | Description |
#   | :--- | :--- | :--- |
#   | `source` (`.`) | `-r`, `--rel`, `-o` | Load libraries (`.bash` -> `.sh` fallback) or module directories (flat by default, recursive with `-r\|--recurse`, caller-relative with `--rel`, optional with `-o\|--optional\|--if-exists`). |
#   | `locate` | `-r`, `--rel`, `-f`, `-E`, `-i`, `-0` | Resolve an asset, module or library path across `LIBSH_PATH` (flat by default, recursive with `-r\|--recurse`, caller-relative with `--rel`); `-f\|--fuzzy` matches literal substrings, `-E\|--regex` matches POSIX ERE, `-i\|--ignore-case`, and `-0\|--null` for `xargs -0`. |
#   | `search` | `-r`, `-a`, `-A`, `-d`, `-v`, `-E`, `-i`, `-0` | Browse available libraries (and top-level modules in flat mode) across `LIBSH_PATH` respecting shadow precedence (`-r` recursive, `-a\|--all` includes `_*`, `-A\|--assets` includes non-shell assets, `-d\|--doc` shows `@brief`, `-v\|--verbose\|--full` shows shadows & functions, `-E\|--regex` POSIX ERE, `-0\|--null` NUL-delimited). |
#   | `doc` / `info` | `-r`, `-v`, `-a`, `-A`, `-0`, `--rel` | Print zero-fork `shdoc` metadata, `@brief` summary, load/asset state, and function list for `libsh`, a library, an allow-listed text asset (`etc/scannable-exts.conf`), or a module directory merged across `LIBSH_PATH` (`-r\|--recurse` traverses sub-modules, `-v\|--verbose\|--full` expands descriptions and signatures, `-a\|--all` includes `_*`, `-A\|--assets` includes assets, `-0\|--null` NUL-delimited). |
#   | `list` (`ls`) | `-r`, `-d`, `-v`, `-0` | Inspect loaded files in load order (`.`\|`sourced`), dependency edges (`tree`), or `LIBSH_PATH` origins and shadows (`paths`); accepts multiple subcommands or `all`, optional prefixes, `-d\|--doc`, and `-v\|--verbose\|--full`. |
#   | `status` | `-d`, `-v`, `-r`, `-a`, `-A`, `-0` | Print `LIBSH_*` runtime summary and loaded counts, or inspect specific libraries/modules/assets (load or `[asset]` state, `@version` / `<MOD>_VERSION`, path, `-d\|--doc` / `-v\|--verbose\|--full` origin, shadows & metadata, `-a\|--all`, `-A\|--assets`, `-0\|--null`). |
#   | `guard` | — | Zero-fork include guard placed at top of libraries (`libsh guard && return 0`). |
#   | `reload` | `--core`, `--all` | Hot-reload core (`--core`\|`libsh`), a single library (`<lib>`), or core followed by all loaded libraries (`--all`), setting `LIBSH_DIRTY=1`. |
#   | `install` | `--prefix`, `--destdir`, `-f`, `-n` | Install components (`all`, `core`, `zudio`, `fob`) into `--prefix` (default `~/.local`), tracking `.libsh-manifest` (including `etc/scannable-exts.conf`) and requiring `-f\|--force` on downgrades. |
#   | `uninstall` | `--prefix`, `--destdir`, `-q` | Remove installed files recorded in `.libsh-manifest` and prune empty directories. |
#   | `env` | — | Print machine-readable `LIBSH_VERSION`, `LIBSH_DIRTY`, `LIBSH_HOME`, and `LIBSH_PATH` `KEY=VALUE` lines. |
#   | `version` | `--min`, `--reqs` | Print `$LIBSH_VERSION` (or a library, module, or asset's version), assert and record a minimum required version (`libsh version --min <ver> [target]` / `libsh min-version <ver> [target]`), or list recorded requirements (`--reqs`). |
#   | `help` / `man` | `-v`, `-h` | Show grouped command overview (`help`), subcommand details (`help <cmd>` / `man <cmd>`), or full paged manual (`help -v` / `man`). |
#
# @example
#   . /path/to/libsh.bash
#   , . core/msg core/trap shm/state
#   , . -r audio
#   worker_py="$(libsh locate audio/fob-bridge.py)"
#   , search -r -d
#   , doc core/msg
#   , info core/msg --full
#   , status core/msg -d
#   , reload core/msg
#   , list . -d
#   , ls paths
#   , list tree
#   , ls all
#   , status
#   , env
#   , install --prefix ~/.local core
#   , install -f --prefix ~/.local all
#
#   , version --min 0.4.4 && echo "Minimum version 0.4.4 success!"
#   , min-version 99.0 || echo "Minimum version 99.0 failed!"
#
# @arg $1 string Subcommand: `source` (`.`), `locate`, `search`, `doc` (`info`), `guard`, `reload`, `list` (`ls`), `install`, `uninstall`, `env`, `status`, `help`, `man`, or `version` (`min-version`, `--version`, `-V`).
# @arg $@ any Subcommand flags (`-r|--recurse`, `--rel`, `-o|--optional|--if-exists`, `-f|--fuzzy`, `-E|--regex`, `-i|--ignore-case`, `-a|--all`, `-A|--assets`, `-d|--doc`, `-v|--verbose|--full`, `-0|--null`, `--min`, `--core`, `--all`, `--prefix`, `--destdir`, `-f|--force`, `-n|--dry-run`, `-q|--quiet`, `--help`, `--version`) and target arguments.
#
# @stdout Canonical file path for `locate`, library & function metadata for `doc`/`info`/`search`/`status`, version string for `version`, dependency output for `list`, runtime summary for `status`, `KEY=VALUE` pairs for `env`, or install/uninstall summary.
# @stderr Usage hints, missing-library diagnostics, downgrade refusal errors, `libsh-env` redirect warnings, or circular dependency chains on error.
#
# @exitcode 0 Command succeeded (including `help`, `version`, and `-o` skipped targets).
# @exitcode 1 Invalid usage, unknown subcommand/option, interactive `--rel`, or downgrade refusal.
# @exitcode 2 Requested library, module directory, asset, search query, core file, or manifest not found.
# @exitcode 3 Circular dependency detected while sourcing libraries.
# @exitcode 4 Sourced library exited or returned non-zero during load.
libsh() {
	if [[ $# -eq 0 ]]; then
		_libsh_usage >&2
		return 1
	fi

	case "${1:-}" in
		-h)
			_libsh_usage
			return 0
			;;
		help|--help)
			shift
			_libsh_help "$@"
			return 0
			;;
		man)
			shift
			_libsh_help -v "$@"
			return 0
			;;
		--version|-V)
			builtin printf '%s\n' "$LIBSH_VERSION"
			return 0
			;;
	esac

	local subcmd="$1"
	shift

	if _libsh_has_help "$@"; then
		_libsh_subcmd_help "$subcmd"
		return 0
	fi

	case "$subcmd" in
		.|source)  _libsh_source "$@" ;;
		guard)     _libsh_guard  "$@" ;;
		locate)    _libsh_locate "$@" ;;
		reload)    _libsh_reload "$@" ;;
		list|ls)   _libsh_list   "$@" ;;
		search)    _libsh_search "$@" ;;
		doc|info)  _libsh_info   "$@" ;;
		install)   _libsh_install   "$@" ;;
		uninstall) _libsh_uninstall "$@" ;;
		env)       _libsh_env       "$@" ;;
		status)    _libsh_status    "$@" ;;
		version)   _libsh_version   "$@" ;;
		min-version) _libsh_version --min "$@" ;;
		load|unload|none|clean|init)
			builtin printf "WARN:  libsh: '%s' is managed by 'libsh-env' (did you mean 'libsh-env %s'?)\n" \
				"$subcmd" "$subcmd${*:+ $*}" >&2
			return 1
			;;
		help|--help|-h) _libsh_usage "$@"; return 0 ;;
		*)	builtin printf 'libsh: unknown command: %s\n' "$subcmd" >&2;
			return 1 ;;
	esac
}

# shdoc ignores comma (','), so we document this above/elsewhere
# @description Zero-friction shorthand alias for `libsh`, works in both scripts and (relevantly) interactive shells.
#
# @example
#   , source core/msg
#   , reload core/msg
#   , . core/msg
#   , ls .
#   , ls tree
#
# @arg $@ any Subcommand and arguments forwarded directly to `libsh`.
# @see libsh
,() { libsh "$@"; }

# Enable tab-completion in interactive shells
if [[ $- == *i* && -r "$LIBSH_HOME/etc/libsh.bash-completions" ]]; then
	# shellcheck source=/dev/null
	. "$LIBSH_HOME/etc/libsh.bash-completions"
fi
