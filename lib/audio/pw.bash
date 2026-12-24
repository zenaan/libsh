# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/pw.bash
# @version 0.1.0
# @brief Zero-subshell PipeWire & WirePlumber node, port, and metadata helpers.
# @description
#   Queries and links PipeWire audio/MIDI nodes and ports via `pw-cli`, `pw-link`,
#   `pw-metadata`, and `wpctl` using pure-Bash stream parsing without `grep`/`awk`/`sed` forks.

# Functions:
#  - get_hardware_sink_id <out_var> [filter]
#  - get_carla_sink_id <out_var>
#  - pw_link_nodes [-d] <out_node_id> <in_node_id>
#  - pw_nodes_linked [-c <min_links>] <out_node_id> <in_node_id>
#  - set_default_sink_by_id <sink_id>
#  - set_default_sink_by_node_name <node_name>
#  - pw_get_default_sink <out_var>

libsh guard && return 0
[[ -v AUDIO_PW_VERSION ]] || readonly AUDIO_PW_VERSION="0.1.0"

libsh source core/msg

# @description Resolve the PipeWire node ID of the first hardware `Audio/Sink` matching an optional filter.
# @arg $1 string Name of the caller variable (`local -n`) to populate with the sink node ID.
# @arg $2 string Optional substring filter matched against `pw-cli ls Node` properties.
# @exitcode 0 Matching hardware sink found.
# @exitcode 1 No matching hardware sink found.
get_hardware_sink_id() {
	local -n _get_hardware_sink_id_out="$1"
	local filter="${2:-}"
	local line="" current_id="" is_sink=0 has_device=0 has_filter=0
	_get_hardware_sink_id_out=""

	while IFS= read -r line; do
		if [[ "$line" == *"id "* && "$line" =~ id[[:space:]]+([0-9]+), ]]; then
			current_id="${BASH_REMATCH[1]}"
			is_sink=0
			has_device=0
			[[ -z "$filter" ]] && has_filter=1 || has_filter=0
		else
			if [[ "$line" == *'media.class = "Audio/Sink"'* ]]; then
				is_sink=1
			elif [[ "$line" == *'device.id = "'* ]]; then
				has_device=1
			fi

			if (( ! has_filter )) && [[ "$line" == *"$filter"* ]]; then
				has_filter=1
			fi

			if (( is_sink && has_device && has_filter )); then
				_get_hardware_sink_id_out="$current_id"
				return 0
			fi
		fi
	done < <(pw-cli ls Node)

	return 1
}

# old version 1:
## Check if Carla's PipeWire MIDI input port is active and ensure Midi Through is linked
#carla_check_port() {
#	if pw-link -i 2>/dev/null | grep -qx "Carla:events-in"; then
#		pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "Carla:events-in" 2>/dev/null || true
#		return 0
#	fi
#	_CARLA_SINK_ID=""
#	return 1
#}

# new version 2. re `pw-link -i`, note port.alias vs port.name in `pw-cli ls Port` varies across PipeWire versions, whereas pw-link -i always prints the exact Carla:events-in alias.
#carla_check_port() {
#	local line="" has_name=0 is_in=0
#	while IFS= read -r line; do
#		if [[ "$line" == *"id "* && "$line" == *", type PipeWire:Interface:Port/"* ]]; then
#			has_name=0
#			is_in=0
#		else
#			if [[ "$line" == *'port.alias = "Carla:events-in"'* || "$line" == *'port.name = "events-in"'* && "$line" == *'Carla'* ]]; then
#				has_name=1
#			elif [[ "$line" == *'port.direction = "in"'* ]]; then
#				is_in=1
#			fi
#			if (( has_name && is_in )); then
#				pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "Carla:events-in" 2>/dev/null || true
#				return 0
#			fi
#		fi
#	done < <(pw-cli ls Port)
#
#	_CARLA_SINK_ID=""
#	return 1
#}

# @description Check whether `Carla:events-in` is active and ensure `Midi-Bridge:Midi Through Port-0 (capture)` is linked.
# @exitcode 0 Carla MIDI input port is active.
# @exitcode 1 Carla MIDI input port not found (`_CARLA_SINK_ID` cleared).
carla_check_port() {
	local line=""
	while IFS= read -r line; do
		if [[ "$line" == *"Carla:events-in"* ]]; then
			pw-link "Midi-Bridge:Midi Through Port-0 (capture)" "Carla:events-in" 2>/dev/null || true
			return 0
		fi
	done < <(pw-link -i 2>/dev/null)

	_CARLA_SINK_ID=""
	return 1
}

# @description Resolve the PipeWire node ID of Carla's virtual `Audio/Sink` (`$CARLA_SINK`, default `carla-virtual-sink`).
# @arg $1 string Name of the caller variable (`local -n`) to populate with the sink node ID.
# @exitcode 0 Carla virtual sink found.
# @exitcode 1 Carla virtual sink not found.
get_carla_sink_id() {
	local -n _get_carla_sink_id_out="$1"
	local line="" current_id="" has_name=0 is_sink=0
	_get_carla_sink_id_out=""

	while IFS= read -r line; do
		if [[ "$line" == *"id "* && "$line" =~ id[[:space:]]+([0-9]+), ]]; then
			current_id="${BASH_REMATCH[1]}"
			has_name=0
			is_sink=0
		else
			if [[ "$line" == *"node.name = \"${CARLA_SINK:-carla-virtual-sink}\""* ]]; then
				has_name=1
			elif [[ "$line" == *'media.class = "Audio/Sink"'* ]]; then
				is_sink=1
			fi

			if (( has_name && is_sink )); then
				_get_carla_sink_id_out="$current_id"
				return 0
			fi
		fi
	done < <(pw-cli ls Node)

	return 1
}

# @description Connect (or disconnect with `-d`) all matching channel/port pairs between two PipeWire nodes.
# @arg $1 string Optional `-d` flag to disconnect ports instead of linking, or `<out_node_id>`.
# @arg $2 string Output node ID (when `-d` is passed) or input node ID.
# @arg $3 string Input node ID (when `-d` is passed).
# @exitcode 0 At least one port pair was linked or unlinked.
# @exitcode 1 Missing arguments or no matching ports linked.
pw_link_nodes() {
	local disconnect=0
	if [[ "${1:-}" == "-d" ]]; then
		disconnect=1
		shift
	fi

	local out_node="${1:-}" in_node="${2:-}"
	if [[ -z "$out_node" || -z "$in_node" ]]; then
		msg_error "audio/pw pw_link_nodes():" "expected [-d] <out_node_id> <in_node_id>."
		return 1
	fi

	local line="" cur_id="" cur_node="" cur_dir="" cur_key=""
	local -A out_ports=() in_ports=()

	while IFS= read -r line; do
		if [[ "$line" == *"id "* && "$line" =~ id[[:space:]]+([0-9]+), ]]; then
			if [[ -n "$cur_id" && -n "$cur_key" ]]; then
				if [[ "$cur_node" == "$out_node" && "$cur_dir" == "out" ]]; then
					out_ports["$cur_key"]="$cur_id"
				elif [[ "$cur_node" == "$in_node" && "$cur_dir" == "in" ]]; then
					in_ports["$cur_key"]="$cur_id"
				fi
			fi
			cur_id="${BASH_REMATCH[1]}"
			cur_node=""
			cur_dir=""
			cur_key=""
		elif [[ "$line" == *'node.id = "'* && "$line" =~ node\.id[[:space:]]*=[[:space:]]*\"([0-9]+)\" ]]; then
			cur_node="${BASH_REMATCH[1]}"
		elif [[ "$line" == *'port.direction = "'* && "$line" =~ port\.direction[[:space:]]*=[[:space:]]*\"([^\"]+)\" ]]; then
			cur_dir="${BASH_REMATCH[1]}"
		elif [[ "$line" == *'audio.channel = "'* && "$line" =~ audio\.channel[[:space:]]*=[[:space:]]*\"([^\"]+)\" ]]; then
			cur_key="${BASH_REMATCH[1]}"
		elif [[ -z "$cur_key" && "$line" == *'port.id = "'* && "$line" =~ port\.id[[:space:]]*=[[:space:]]*\"([^\"]+)\" ]]; then
			cur_key="${BASH_REMATCH[1]}"
		fi
	done < <(pw-cli ls Port)

	if [[ -n "$cur_id" && -n "$cur_key" ]]; then
		if [[ "$cur_node" == "$out_node" && "$cur_dir" == "out" ]]; then
			out_ports["$cur_key"]="$cur_id"
		elif [[ "$cur_node" == "$in_node" && "$cur_dir" == "in" ]]; then
			in_ports["$cur_key"]="$cur_id"
		fi
	fi

	if (( ${#out_ports[@]} == 0 || ${#in_ports[@]} == 0 )); then
		return 1
	fi

	local ch="" count=0
	for ch in "${!out_ports[@]}"; do
		if [[ -n "${in_ports[$ch]:-}" ]]; then
			if (( disconnect )); then
				pw-link -d "${out_ports[$ch]}" "${in_ports[$ch]}" && (( ++count ))
			else
				pw-link "${out_ports[$ch]}" "${in_ports[$ch]}" && (( ++count ))
			fi
		fi
	done

	(( count > 0 ))
}

# @description Set the default WirePlumber audio sink by numeric node ID.
# @arg $1 string PipeWire/WirePlumber numeric sink ID.
# @exitcode 0 Default sink updated.
# @exitcode 1 Missing sink ID or `wpctl` failure.
set_default_sink_by_id() {
	local sink_id="${1:-}"
	if [[ -z "$sink_id" ]]; then
		msg_error "audio/pw set_default_sink_by_id():" "missing sink ID."
		return 1
	fi

	wpctl set-default "$sink_id"
}

# @description Set `default.configured.audio.sink` in PipeWire metadata by node name.
# @arg $1 string PipeWire `node.name` string.
# @exitcode 0 Metadata updated.
# @exitcode 1 Missing node name or `pw-metadata` failure.
set_default_sink_by_node_name() {
	local node_name="${1:-}"
	if [[ -z "$node_name" ]]; then
		msg_error "audio/pw set_default_sink_by_node_name():" "missing node name."
		return 1
	fi

	pw-metadata 0 default.configured.audio.sink "{\"name\":\"$node_name\"}" Spa:String:JSON >/dev/null
}

# @description Check whether at least `<min_links>` (default `1`) active links exist from `<out_node_id>` to `<in_node_id>`.
# @arg $1 string Optional `-c <min_links>` minimum link count flag, or `<out_node_id>`.
# @arg $2 string Minimum link count, or `<in_node_id>`.
# @exitcode 0 Required number of links exist.
# @exitcode 1 Fewer links than required or invalid arguments.
pw_nodes_linked() {
	local min_links=1
	if [[ "${1:-}" == "-c" ]]; then
		min_links="${2:-}"
		if [[ -z "$min_links" || ! "$min_links" =~ ^[1-9][0-9]*$ ]]; then
			msg_error "audio/pw pw_nodes_linked():" "-c requires a positive integer."
			return 1
		fi
		shift 2
	fi

	local out_node="${1:-}" in_node="${2:-}"
	if [[ -z "$out_node" || -z "$in_node" ]]; then
		msg_error "audio/pw pw_nodes_linked():" "expected [-c <min_links>] <out_node_id> <in_node_id>."
		return 1
	fi

	local line="" has_out=0 has_in=0 count=0

	while IFS= read -r line; do
		if [[ "$line" == *"id "* && "$line" == *", type PipeWire:Interface:Link/"* ]]; then
			has_out=0
			has_in=0
		else
			if [[ "$line" == *"output.node = \"$out_node\""* ]]; then
				has_out=1
			elif [[ "$line" == *"input.node = \"$in_node\""* ]]; then
				has_in=1
			fi

			if (( has_out && has_in )); then
				(( ++count >= min_links )) && return 0
				has_out=0
				has_in=0
			fi
		fi
	done < <(pw-cli ls Link)

	return 1
}

# @description Retrieve the currently active `default.audio.sink` node name from PipeWire metadata.
# @arg $1 string Name of the caller variable (`local -n`) to populate with the sink node name.
# @exitcode 0 Default sink name retrieved.
# @exitcode 1 `default.audio.sink` entry not found in `pw-metadata 0`.
pw_get_default_sink() {
	local -n _pw_get_default_sink_out="$1"
	local line=""
	_pw_get_default_sink_out=""

	while IFS= read -r line; do
		if [[ "$line" == *"key:'default.audio.sink'"* && "$line" =~ \"name\":\"([^\"]+)\" ]]; then
			_pw_get_default_sink_out="${BASH_REMATCH[1]}"
			return 0
		fi
	done < <(pw-metadata 0)

	return 1
}

