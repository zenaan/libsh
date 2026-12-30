# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/core/yaml.bash
# @version 0.1.0
# @brief Layered YAML-to-Bash compiler and mtime-cached config loader.
# @description
#   Compiles one or more YAML files (merged left-to-right; later definitions
#   override earlier ones) via `lib/core/yaml-compile.py` into sourceable GNU
#   Bash associative arrays (`CFG_FLAT`, `CFG_SETTINGS`, etc.).

libsh guard && return 0
[[ -v CORE_YAML_VERSION ]] || readonly CORE_YAML_VERSION="0.1.0"

libsh source core/msg

_YAML_COMPILER_PY=""

_yaml_ensure_compiler() {
	if [[ -z "$_YAML_COMPILER_PY" ]]; then
		_YAML_COMPILER_PY="$(libsh locate --rel yaml-compile.py)" \
			|| msg_fatal "Missing YAML compiler:" "core/yaml-compile.py"
	fi
}

# @description Validate syntax and schema rules across one or more layered YAML files.
# @arg $@ string One or more YAML file paths (merged left-to-right).
# @exitcode 0 Valid YAML and schema.
# @exitcode 1 Parse or schema validation error.
yaml_lint() {
	(( $# > 0 )) || msg_fatal "yaml_lint requires at least one YAML file" ""
	_yaml_ensure_compiler
	python3 "$_YAML_COMPILER_PY" --lint "$@"
}

# @description Compile layered YAML files into an atomic sourceable Bash file.
# @arg $1 string Destination `.bash` file path.
# @arg $@ string One or more YAML file paths (merged left-to-right).
yaml_compile() {
	local out_file="${1:-}"
	local out_dir="${out_file%/*}"
	if [[ "$out_file" == */* && -n "$out_dir" && ! -d "$out_dir" ]]; then
		mkdir -p -- "$out_dir"
	fi
	shift || true
	[[ -n "$out_file" && $# -gt 0 ]] || msg_fatal "Usage:" "yaml_compile <out.bash> <file.yml>..."
	_yaml_ensure_compiler
	python3 "$_YAML_COMPILER_PY" -o "$out_file" "$@"
}

# @description Load layered YAML configs via an mtime-cached compiled Bash file.
#   Recompiles only when any source YAML or the compiler script is newer than `$cache_file`.
# @arg $1 string Cache `.bash` path (e.g., `$STATE_DIR/config.compiled.bash`).
# @arg $@ string One or more YAML file paths (merged left-to-right).
yaml_load() {
	local cache_file="${1:-}"
	shift || true
	[[ -n "$cache_file" && $# -gt 0 ]] || msg_fatal "Usage:" "yaml_load <cache.bash> <file.yml>..."
	_yaml_ensure_compiler

	local needs_rebuild=0 src=""
	if [[ ! -r "$cache_file" || "$_YAML_COMPILER_PY" -nt "$cache_file" ]]; then
		needs_rebuild=1
	else
		for src in "$@"; do
			if [[ "$src" -nt "$cache_file" ]]; then
				needs_rebuild=1
				break
			fi
		done
	fi

	if (( needs_rebuild )); then
		yaml_compile "$cache_file" "$@" || return 1
	fi

	# shellcheck source=/dev/null
	. "$cache_file"
}
