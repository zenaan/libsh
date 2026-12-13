# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# LibSH audio/pw - zero-subshell PipeWire & WirePlumber node, port, and metadata helpers
#
# Functions:
#  - get_hardware_sink_id <out_var> [filter]
#  - get_carla_sink_id <out_var>
#  - pw_link_nodes [-d] <out_node_id> <in_node_id>
#  - pw_nodes_linked [-c <min_links>] <out_node_id> <in_node_id>
#  - set_default_sink_by_id <sink_id>
#  - set_default_sink_by_node_name <node_name>
#  - pw_get_default_sink <out_var>

libsh guard && return 0

libsh source core/msg

get_hardware_sink_id() {
	if [[ -z "${1:-}" || "$1" == "_out_id" ]]; then
		msg_error "audio/pw get_hardware_sink_id():" "missing or invalid ID varname."
		return 1
	fi
	local -n _out_id="$1"
	local filter="${2:-}"
	local line="" current_id="" is_sink=0 has_device=0 has_filter=0
	_out_id=""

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
				_out_id="$current_id"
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

# new version 3.
# Check if Carla's PipeWire MIDI input port is active and ensure Midi Through is linked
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

get_carla_sink_id() {
	if [[ -z "${1:-}" || "$1" == "_out_id" ]]; then
		msg_error "audio/pw get_carla_sink_id():" "missing or invalid ID varname."
		return 1
	fi
	local -n _out_id="$1"
	local line="" current_id="" has_name=0 is_sink=0
	_out_id=""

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
				_out_id="$current_id"
				return 0
			fi
		fi
	done < <(pw-cli ls Node)

	return 1
}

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

set_default_sink_by_id() {
	local sink_id="${1:-}"
	if [[ -z "$sink_id" ]]; then
		msg_error "audio/pw set_default_sink_by_id():" "missing sink ID."
		return 1
	fi

	wpctl set-default "$sink_id"
}

set_default_sink_by_node_name() {
	local node_name="${1:-}"
	if [[ -z "$node_name" ]]; then
		msg_error "audio/pw set_default_sink_by_node_name():" "missing node name."
		return 1
	fi

	pw-metadata 0 default.configured.audio.sink "{\"name\":\"$node_name\"}" Spa:String:JSON >/dev/null
}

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

pw_get_default_sink() {
	if [[ -z "${1:-}" || "$1" == "_out_name" ]]; then
		msg_error "audio/pw pw_get_default_sink():" "missing or invalid varname."
		return 1
	fi
	local -n _out_name="$1"
	local line=""
	_out_name=""

	while IFS= read -r line; do
		if [[ "$line" == *"key:'default.audio.sink'"* && "$line" =~ \"name\":\"([^\"]+)\" ]]; then
			_out_name="${BASH_REMATCH[1]}"
			return 0
		fi
	done < <(pw-metadata 0)

	return 1
}

