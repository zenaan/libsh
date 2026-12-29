# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/host/carla_osc.bash
# @version 0.1.0
# @brief Multi-instance Carla OSC & MIDI-CC host adapter with generic .carxp slot resolution.

libsh guard && return 0
[[ -v AUDIO_HOST_CARLA_OSC_VERSION ]] || readonly AUDIO_HOST_CARLA_OSC_VERSION="0.1.0"

libsh source core/msg audio/scale

: "${AUDIO_MIDI_SEND_FN:=}"
: "${AUDIO_OSC_SEND_FN:=}"

# Per-host state keyed by <host_id> (e.g., "carla")
declare -gA _carla_osc_url=()        # host_id -> osc.tcp://127.0.0.1:22752
declare -gA _carla_listener_url=()   # host_id -> osc.tcp://127.0.0.1:9752/
declare -gA _carla_plugin_ids=()     # "${host_id}:${plugin_name}" -> slot_id (0, 1, ...)
declare -gA _carla_id_to_name=()     # "${host_id}:${slot_id}" -> plugin_name

_carla_osc_dispatch() {
	local _h_url="$1" _h_path="$2" _h_types="${3:-}" _h_arg="${4:-}"
	if [[ -n "${AUDIO_OSC_SEND_FN:-}" ]] && declare -F "$AUDIO_OSC_SEND_FN" >/dev/null; then
		"$AUDIO_OSC_SEND_FN" "$_h_url" "$_h_path" "$_h_types" "$_h_arg"
		return $?
	fi
	if [[ -n "$_h_types" ]]; then
		oscsend "$_h_url" "$_h_path" "$_h_types" "$_h_arg" 2>/dev/null
	else
		oscsend "$_h_url" "$_h_path" 2>/dev/null
	fi
}

_carla_midi_dispatch() {
	local _h_port="$1" _h_hex="$2"
	if [[ -n "${AUDIO_MIDI_SEND_FN:-}" ]] && declare -F "$AUDIO_MIDI_SEND_FN" >/dev/null; then
		"$AUDIO_MIDI_SEND_FN" "$_h_port" "$_h_hex"
		return $?
	fi
	aseqsend -p "$_h_port" "$_h_hex" 2>/dev/null
}

# @description Default inbound host parameter callback (overridden by daemon router).
# @arg $1 string Host ID (e.g. `carla`).
# @arg $2 string Plugin name (e.g. `Stereo Balance Control`).
# @arg $3 string Semantic target (`host.volume`, `host.dry_wet`, `param:<idx>`).
# @arg $4 string Raw float value string from Carla.
fob_on_host_event() {
	(( ${DEBUG:-0} > 0 )) && msg_debug "[HOST EVENT]" "$*"
	return 0
}

# @description Resolve active .carxp path from desktop entry if not explicitly provided.
host_carla_find_carxp() {
	local -n _audio_host_carla_find_carxp_out="$1"
	local _h_desktop="${2:-}"
	_audio_host_carla_find_carxp_out=""

	# 1. Explicit env override
	if [[ -n "${CARLA_CARXP:-}" && -r "${CARLA_CARXP/#\~/$HOME}" ]]; then
		_audio_host_carla_find_carxp_out="${CARLA_CARXP/#\~/$HOME}"
		return 0
	fi

	# 2. Running Carla process arguments (avoids matching editors like `vim other.carxp`)
	local _h_line="" _h_path=""
	while IFS= read -r _h_line; do
		if [[ "$_h_line" =~ ([^[:space:]\"\']+?\.carxp) ]]; then
			_h_path="${BASH_REMATCH[1]/#\~/$HOME}"
			if [[ -r "$_h_path" ]]; then
				_audio_host_carla_find_carxp_out="$_h_path"
				return 0
			fi
		fi
	done < <(pgrep -af '(^|/)(python3?[[:space:]]+[^[:space:]]*/)?carla([[:space:]]|$)' 2>/dev/null || true)

	# 3. Fallback to ~/.local/share/applications/carla*.desktop
	local -a _h_files=()
	if [[ -n "$_h_desktop" ]]; then
		_h_files=("$_h_desktop")
	else
		_h_files=("$HOME/.local/share/applications"/carla*.desktop)
	fi

	local _h_df=""
	for _h_df in "${_h_files[@]}"; do
		[[ -r "$_h_df" ]] || continue
		_h_path="$(grep -oP '^Exec=.*?(?:[[:space:]]|["'\''])\K[^"'\''[:space:]]+\.carxp' "$_h_df" || true)"
		_h_path="${_h_path/#\~/$HOME}"
		if [[ -r "$_h_path" ]]; then
			_audio_host_carla_find_carxp_out="$_h_path"
			return 0
		fi
	done

	return 1
}

#host_carla_find_carxp() {
#	local -n _audio_host_carla_find_carxp_out="$1"
#	local _h_desktop="${2:-$HOME/.local/share/applications/carla.desktop}"
#	_audio_host_carla_find_carxp_out=""
#	[[ -r "$_h_desktop" ]] || return 1
#
#	local _h_path=""
#	_h_path="$(grep -oP '^Exec=.*?(?:[[:space:]]|["'\''])\K[^"'\''[:space:]]+\.carxp' "$_h_desktop" || true)"
#	_h_path="${_h_path/#\~/$HOME}"
#	[[ -r "$_h_path" ]] || return 1
#
#	_audio_host_carla_find_carxp_out="$_h_path"
#	return 0
#}

# @description Pre-populate plugin name <-> rack slot ID maps from a .carxp XML preset.
#   Provides immediate slot resolution when fob starts after Carla is already running.
# @arg $1 string Host ID (e.g. `carla`).
# @arg $2 string Optional .carxp file path (auto-detected from carla.desktop if omitted).
host_carla_load_carxp() {
	local _h_id="$1" _h_carxp="${2:-}"
	if [[ -z "$_h_carxp" ]]; then
		if ! host_carla_find_carxp _h_carxp; then
			(( ${DEBUG:-0} > 0 )) && msg_debug "[CARLA CARXP]" "no .carxp file found for fallback slot map"
			return 0
		fi
	fi
	[[ -r "$_h_carxp" ]] || return 0

	local _h_idx="" _h_name=""
	while IFS=$'\t' read -r _h_idx _h_name; do
		[[ -n "$_h_idx" && -n "$_h_name" ]] || continue
		_carla_plugin_ids["${_h_id}:${_h_name}"]="$_h_idx"
		_carla_id_to_name["${_h_id}:${_h_idx}"]="$_h_name"
	done < <(python3 -c '
import sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
for idx, plugin in enumerate(tree.findall(".//Plugin")):
    name = (plugin.findtext("./Info/Name") or "").strip()
    if name:
        print(f"{idx}\t{name}")
' "$_h_carxp" 2>/dev/null)

	(( ${DEBUG:-0} > 0 )) && msg_debug "[CARLA CARXP]" "loaded slot map from $_h_carxp"
	return 0
}

# @description Query a plugin's numeric rack slot ID by exact plugin name.
host_carla_get_plugin_id() {
	local -n _audio_host_carla_get_plugin_id_out="$1"
	local _h_id="$2" _h_name="$3"
	_audio_host_carla_get_plugin_id_out="${_carla_plugin_ids[${_h_id}:${_h_name}]:-}"
	[[ -n "$_audio_host_carla_get_plugin_id_out" ]]
}

# @description Clear cached slot maps for <host_id> on disconnect.
host_carla_reset() {
	local _h_id="$1" _h_k=""
	for _h_k in "${!_carla_plugin_ids[@]}"; do
		[[ "$_h_k" == "${_h_id}:"* ]] && unset '_carla_plugin_ids[$_h_k]'
	done
	for _h_k in "${!_carla_id_to_name[@]}"; do
		[[ "$_h_k" == "${_h_id}:"* ]] && unset '_carla_id_to_name[$_h_k]'
	done
}

# @description Initialize host connection: load .carxp slot fallback and send OSC /register.
host_carla_init() {
	local _h_id="$1" _h_osc_url="$2" _h_listener_url="$3" _h_carxp="${4:-}"
	_carla_osc_url["$_h_id"]="$_h_osc_url"
	_carla_listener_url["$_h_id"]="$_h_listener_url"

	host_carla_reset "$_h_id"
	host_carla_load_carxp "$_h_id" "$_h_carxp"
	_carla_osc_dispatch "$_h_osc_url" /register s "$_h_listener_url" || true
}

# @description Parse one inbound oscdump line for <host_id> and dispatch normalized events.
host_carla_parse() {
	local _h_id="$1" _h_payload="$2"
	local _ts="" _path="" _types="" _op="" _pid="" _v1="" _v2="" _v3="" _valf="" _vals=""

	read -r _ts _path _types _op _pid _v1 _v2 _v3 _valf _vals <<< "$_h_payload"
	[[ "$_path" == *"/cb" ]] || return 0
	[[ "$_op" =~ ^[0-9]+$ ]] || return 0
	(( _op == 42 )) && return 0

	(( ${DEBUG:-0} > 0 )) && msg_debug "[HOST:$_h_id -> FOB]" "op=$_op plugin=$_pid p1=$_v1 p2=$_v2 f=$_valf s=$_vals"

	# Opcode 1: ENGINE_CALLBACK_PLUGIN_ADDED (_pid = rack slot ID)
	# Opcode 20: ENGINE_CALLBACK_PATCHBAY_CLIENT_ADDED (_v2 = rack slot ID, -1 if system client)
	if (( _op == 1 || _op == 20 )); then
		local _slot="$_pid"
		(( _op == 20 )) && _slot="$_v2"
		if [[ "$_slot" =~ ^[0-9]+$ ]] && [[ "$_h_payload" =~ \"([^\"]+)\"[[:space:]]*$ ]]; then
			local _pname="${BASH_REMATCH[1]}"
			_carla_plugin_ids["${_h_id}:${_pname}"]="$_slot"
			_carla_id_to_name["${_h_id}:${_slot}"]="$_pname"
		fi
		return 0
	fi

	# Opcode 5: ENGINE_CALLBACK_PARAMETER_VALUE_CHANGED
	(( _op == 5 )) || return 0
	[[ -n "$_pid" ]] || return 0

	local _pname="${_carla_id_to_name[${_h_id}:${_pid}]:-}"
	[[ -n "$_pname" ]] || return 0

	local _target=""
	case "$_v1" in
		-2) _target="host.dry_wet" ;;
		-4) _target="host.volume" ;;
		-5) _target="host.balance_left" ;;
		-6) _target="host.balance_right" ;;
		*)
			[[ "$_v1" =~ ^[0-9]+$ ]] || return 0
			_target="param:${_v1}"
			;;
	esac

	fob_on_host_event "$_h_id" "$_pname" "$_target" "$_valf"
	return 0
}

# @description Send a canonical [0..1000000] value to a Carla MIDI-mapped control as 7-bit CC.
host_carla_send_cc() {
	local _h_port="$1" _h_mch_hex="$2" _h_cc_hex="$3" _h_norm="$4"
	local _cc=0 _val_hex=""
	scale_from_norm _cc midi_7bit 0 127 "$_h_norm" || return 1
	printf -v _val_hex '%02X' "$_cc"
	_carla_midi_dispatch "$_h_port" "$_h_mch_hex $_h_cc_hex $_val_hex"
}

# @description Probe a running Carla OSC server for live plugin slots, parameter values, and MIDI CC/Channel mappings.
#
# @arg $1 string Carla OSC URL (e.g. `osc.tcp://127.0.0.1:22752`).
# @stdout Tab-separated lines (`PLUGIN`, `PARAM`, `MIDI`).
# @exitcode 0 Carla responded cleanly.
# @exitcode 1 Connection failed or Carla is not running.
host_carla_probe_live() {
	local osc_url="${1:-osc.tcp://127.0.0.1:22752}"

	python3 - "$osc_url" <<'PY'
import select, socket, struct, sys, time
from urllib.parse import urlparse

u = urlparse(sys.argv[1])
host = u.hostname or "127.0.0.1"
port = u.port or 22752

def osc_pad(b):
    return b + (b"\x00" * (4 - (len(b) % 4)))

def pack_osc(path, types="", *args):
    pkt = osc_pad(path.encode()) + osc_pad(("," + types).encode())
    for t, a in zip(types, args):
        if t == "s":
            pkt += osc_pad(str(a).encode())
        elif t == "i":
            pkt += struct.pack(">i", int(a))
    return struct.pack(">I", len(pkt)) + pkt

def read_osc_str(buf, off):
    end = buf.find(b"\x00", off)
    if end < 0:
        return "", len(buf)
    s = buf[off:end].decode("utf-8", errors="replace")
    nxt = (end + 4) & ~3
    return s, nxt

def parse_osc_msg(pkt):
    path, off = read_osc_str(pkt, 0)
    tags, off = read_osc_str(pkt, off)
    vals = []
    for t in tags.lstrip(","):
        if t == "i":
            vals.append(struct.unpack(">i", pkt[off:off+4])[0]); off += 4
        elif t == "f":
            vals.append(struct.unpack(">f", pkt[off:off+4])[0]); off += 4
        elif t == "s":
            s, off = read_osc_str(pkt, off)
            vals.append(s)
    return path, vals

try:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(4)
    srv.setblocking(False)
    lport = srv.getsockname()[1]
    lurl = f"osc.tcp://127.0.0.1:{lport}/"

    conns = []
    bufs = {}
    packets = []

    with socket.create_connection((host, port), timeout=1.0) as cli:
        cli.sendall(pack_osc("/register", "s", lurl))
        deadline = time.monotonic() + 0.35
        while time.monotonic() < deadline:
            rlist = [srv] + conns
            r, _, _ = select.select(rlist, [], [], 0.05)
            for s in r:
                if s is srv:
                    c, _ = srv.accept()
                    c.setblocking(False)
                    conns.append(c)
                    bufs[c] = b""
                else:
                    chunk = s.recv(4096)
                    if not chunk:
                        conns.remove(s)
                        s.close()
                        continue
                    bufs[s] += chunk
                    while len(bufs[s]) >= 4:
                        plen = struct.unpack(">I", bufs[s][:4])[0]
                        if len(bufs[s]) < 4 + plen:
                            break
                        packets.append(bufs[s][4:4+plen])
                        bufs[s] = bufs[s][4+plen:]
        cli.sendall(pack_osc("/unregister", "s", lurl))

    for c in conns:
        c.close()
    srv.close()

    for pkt in packets:
        path, vals = parse_osc_msg(pkt)
        if path != "/carla/cb" or len(vals) < 7:
            continue
        op, p1, p2, p3, p4, valf, sval = vals[:7]
        if op == 1:
            print(f"PLUGIN\t{p1}\t{sval}")
        elif op == 5:
            print(f"PARAM\t{p1}\t{p2}\t{valf:.6f}")
        elif op == 7:
            print(f"MIDI_CC\t{p1}\t{p2}\t{p3}")
        elif op == 8:
            print(f"MIDI_CH\t{p1}\t{p2}\t{p3 + 1 if p3 >= 0 else -1}")
except OSError as exc:
    print(f"WARN: Could not connect to Carla at {sys.argv[1]}: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}
