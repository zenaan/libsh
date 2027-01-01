#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/ctrl/midi_surface.bash
# @version 0.1.0
# @brief Declarative YAML-driven MIDI control surface driver engine.
# @description
#   Generic, multi-instance hardware abstraction layer for MIDI control surfaces
#   (`dev_id` = `fp1`, `fp2`, ...). Compiles and executes declarative surface
#   definitions (`lib/audio/ctrl/<model>/driver.yml`) so new controllers require
#   zero imperative parsing or feedback code.

libsh guard && return 0
[[ -v AUDIO_CTRL_MIDI_SURFACE_VERSION ]] || readonly AUDIO_CTRL_MIDI_SURFACE_VERSION="0.1.0"

libsh source core/msg

# Optional transport hook injected by daemon (falls back to `aseqsend`)
: "${AUDIO_MIDI_SEND_FN:=}"

# Per-instance runtime state keyed by <dev_id>
declare -gA _ms_model=()         # dev_id -> model name (e.g. "faderport_v1")
declare -gA _ms_port=()          # dev_id -> ALSA port name/addr (e.g. "FaderPort")
declare -gA _ms_touched=()       # dev_id -> 0 | 1
declare -gA _ms_msb=()           # dev_id -> 0..127 (multi-byte CC MSB latch)
declare -gA _ms_boot_warned=()   # dev_id -> 0 | 1
declare -gA _ms_led_cache=()     # "${dev_id}:${note}" -> 0 | 1
declare -gA _ms_last_norm=()     # dev_id -> last commanded motor position (0..1000000)

# Compiled per-model declarative driver tables keyed by <model>
declare -gA _ms_drv_loaded=()         # model -> 1
declare -gA _ms_drv_default_port=()   # model -> default ALSA port
declare -gA _ms_drv_pw_keepalive=()   # model -> 0 | 1
declare -gA _ms_drv_pw_capture=()     # model -> PipeWire capture port
declare -gA _ms_drv_pw_match=()       # model -> PipeWire playback substring
declare -gA _ms_drv_init_hex=()       # model -> startup MIDI/SysEx hex
declare -gA _ms_drv_suspend_hex=()    # model -> suspend MIDI hex
declare -gA _ms_drv_boot_warn_ccs=()  # model -> ",15,47,"
declare -gA _ms_drv_boot_warn_msg=()  # model -> warning text
declare -gA _ms_drv_touch_ev=()       # model -> "Polyphonic:aftertouch:127"
declare -gA _ms_drv_touch_fb_note=()  # model -> fallback Note number (e.g. "104")
declare -gA _ms_drv_fader_msb_cc=()   # model -> MSB CC int (e.g. "0")
declare -gA _ms_drv_fader_lsb_cc=()   # model -> LSB CC int (e.g. "32")
declare -gA _ms_drv_fader_max=()      # model -> max raw value (e.g. "1000")
declare -gA _ms_drv_fader_shift=()    # model -> MSB left-shift bits (e.g. "3" for 10-bit, "7" for 14-bit)
declare -gA _ms_drv_fader_rshift=()   # model -> LSB right-shift bits (e.g. "4" for 10-bit, "0" for 14-bit)
declare -gA _ms_drv_fader_ch=()       # model -> outbound MIDI channel (0..15)
declare -gA _ms_drv_fader_2pulse=()   # model -> two-pulse travel threshold (e.g. "500000", 0=disabled)
declare -gA _ms_drv_pan_invert=()     # model -> 0 | 1
declare -gA _ms_drv_led_status=()     # model -> status hex byte (e.g. "A0")
declare -gA _ms_drv_led_bank_rev=()   # model -> bank bit-reversal size (e.g. "8", 0=none)
declare -gA _ms_drv_led_min=()        # model -> min LED note (e.g. "0")
declare -gA _ms_drv_led_max=()        # model -> max LED note (e.g. "23")
declare -gA _ms_drv_note_to_ctrl=()   # "${model}:${note}" -> semantic ctrl_id
declare -gA _ms_drv_ctrl_to_note=()   # "${model}:${ctrl_id}" -> raw note int

_ms_midi_send() {
	local _port="$1" _hex="$2"
	if [[ -n "${AUDIO_MIDI_SEND_FN:-}" ]] && declare -F "$AUDIO_MIDI_SEND_FN" >/dev/null; then
		"$AUDIO_MIDI_SEND_FN" "$_port" "$_hex"
		return $?
	fi
	aseqsend -p "$_port" "$_hex" 2>/dev/null
}

# @description Default normalized control event callback (overridden by daemon router).
fob_on_ctrl_event() {
	(( ${DEBUG:-0} > 0 )) && msg_debug "[CTRL EVENT]" "$*"
	return 0
}

# @description Load and cache a declarative surface driver (`lib/audio/ctrl/<model>/driver.yml`).
ctrl_surface_load_model() {
	local _model="$1"
	[[ "${_ms_drv_loaded[$_model]:-0}" == "1" ]] && return 0

	local _drv_yml=""
	_drv_yml="$(libsh locate "audio/ctrl/${_model}/driver.yml" 2>/dev/null)" || {
		msg_error "Surface driver definition not found:" "audio/ctrl/${_model}/driver.yml"
		return 1
	}

	local _compiled=""
	_compiled="$(python3 - "$_drv_yml" "$_model" <<'PY'
import shlex, sys, yaml

path, model = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as fh:
    doc = yaml.safe_load(fh) or {}

if str(doc.get("schema_version", "")) != "1":
    sys.stderr.write(f"Unsupported driver schema_version in {path}: {doc.get('schema_version')}\n")
    sys.exit(1)

q = shlex.quote
m = q(model)
out = []
tp = doc.get("transport") or {}
pw = tp.get("pipewire_keepalive") or {}
lc = doc.get("lifecycle") or {}

out.append(f"_ms_drv_default_port[{m}]={q(str(tp.get('default_port', '')))}")
out.append(f"_ms_drv_pw_keepalive[{m}]={'1' if pw.get('enabled') else '0'}")
out.append(f"_ms_drv_pw_capture[{m}]={q(str(pw.get('capture_port', '')))}")
out.append(f"_ms_drv_pw_match[{m}]={q(str(pw.get('playback_match', '(playback)')))}")
out.append(f"_ms_drv_init_hex[{m}]={q(' '.join(str(lc.get('init_hex', '')).split()))}")
out.append(f"_ms_drv_suspend_hex[{m}]={q(' '.join(str(lc.get('suspend_hex', '')).split()))}")

warns = doc.get("boot_warnings") or []
if warns:
    w0 = warns[0]
    ccs = (w0.get("match") or {}).get("arg1_in") or []
    out.append(f"_ms_drv_boot_warn_ccs[{m}]={q(',' + ','.join(str(c) for c in ccs) + ',')}")
    out.append(f"_ms_drv_boot_warn_msg[{m}]={q(str(w0.get('message', '')))}")

for inp in doc.get("inputs") or []:
    kind = inp.get("kind")
    ctrl = inp.get("ctrl", "")
    if kind == "gate" and ctrl == "fader_touch":
        for r in inp.get("rules") or []:
            if r.get("ev") == "Polyphonic":
                sub = r.get("sub", "aftertouch")
                arg1 = r.get("arg1", 127)
                out.append(f"_ms_drv_touch_ev[{m}]={q(f'Polyphonic:{sub}:{arg1}')}")
            elif r.get("ev") == "Note":
                arg1 = r.get("arg1", 104)
                out.append(f"_ms_drv_touch_fb_note[{m}]={q(str(arg1))}")
    elif kind == "abs" and ctrl == "fader":
        max_raw = int(inp.get("max_raw", 1000))
        is_14bit = max_raw > 1024
        out.append(f"_ms_drv_fader_msb_cc[{m}]={q(str(inp.get('msb_cc', 0)))}")
        out.append(f"_ms_drv_fader_lsb_cc[{m}]={q(str(inp.get('lsb_cc', 32)))}")
        out.append(f"_ms_drv_fader_max[{m}]={q(str(max_raw))}")
        out.append(f"_ms_drv_fader_shift[{m}]={'7' if is_14bit else '3'}")
        out.append(f"_ms_drv_fader_rshift[{m}]={'0' if is_14bit else '4'}")
    elif kind == "rel" and ctrl == "pan_encoder":
        out.append(f"_ms_drv_pan_invert[{m}]={'1' if inp.get('invert') else '0'}")
    elif kind == "btn":
        for note_num, cid in (inp.get("notes") or {}).items():
            out.append(f"_ms_drv_note_to_ctrl[{q(f'{model}:{note_num}')}]={q(str(cid))}")
            out.append(f"_ms_drv_ctrl_to_note[{q(f'{model}:{cid}')}]={q(str(note_num))}")

fb = doc.get("feedback") or {}
ff = fb.get("fader") or {}
fl = fb.get("leds") or {}
nrange = fl.get("note_range") or [0, 23]
out.append(f"_ms_drv_fader_ch[{m}]={q(str(ff.get('channel', 0)))}")
out.append(f"_ms_drv_fader_2pulse[{m}]={q(str(ff.get('two_pulse_threshold', 0)))}")
out.append(f"_ms_drv_led_status[{m}]={q(str(fl.get('status_hex', 'A0')))}")
out.append(f"_ms_drv_led_bank_rev[{m}]={q(str(fl.get('bank_bit_reverse', 0)))}")
out.append(f"_ms_drv_led_min[{m}]={q(str(nrange[0]))}")
out.append(f"_ms_drv_led_max[{m}]={q(str(nrange[1]))}")
out.append(f"_ms_drv_loaded[{m}]=1")

sys.stdout.write("\n".join(out) + "\n")
PY
)" || return 1

	eval "$_compiled"
	return 0
}

# @description Bind a surface instance ID (<dev_id>) to a declarative <model> and ALSA <port>.
ctrl_surface_bind() {
	local _dev_id="$1" _model="$2" _port="${3:-}"
	ctrl_surface_load_model "$_model" || return 1
	_ms_model["$_dev_id"]="$_model"
	_ms_port["$_dev_id"]="${_port:-${_ms_drv_default_port[$_model]:-}}"
	return 0
}

# @description Keep PipeWire USB-MIDI OUT stream awake when required by the surface driver.
ctrl_surface_keepalive_usb_out() {
	local _dev_id="$1"
	local _model="${_ms_model[$_dev_id]:-}"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -n "$_model" && -n "$_port" ]] || return 0
	[[ "${_ms_drv_pw_keepalive[$_model]:-0}" == "1" ]] || return 0
	command -v pw-link >/dev/null 2>&1 || return 0

	local _cap="${_ms_drv_pw_capture[$_model]:-}"
	local _match="${_ms_drv_pw_match[$_model]:-(playback)}"
	[[ -n "$_cap" ]] || return 0

	local _line="" _ctrl_in=""
	while IFS= read -r _line; do
		if [[ "$_line" == *"$_port"* && "$_line" == *"$_match"* ]]; then
			_ctrl_in="$_line"
			break
		fi
	done < <(pw-link -i 2>/dev/null)

	if [[ -n "$_ctrl_in" ]]; then
		pw-link "$_cap" "$_ctrl_in" 2>/dev/null || true
	fi
	return 0
}

# @description Initialize hardware handshake and clear LED cache for <dev_id>.
ctrl_surface_init() {
	local _dev_id="$1"
	local _model="${_ms_model[$_dev_id]:-}"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -n "$_model" && -n "$_port" ]] || return 1

	ctrl_surface_keepalive_usb_out "$_dev_id"

	local _init_hex="${_ms_drv_init_hex[$_model]:-}"
	if [[ -n "$_init_hex" ]]; then
		if ! _ms_midi_send "$_port" "$_init_hex" 2>/dev/null; then
			msg_error "Surface ($_dev_id:$_model) not found on" "'$_port'"
			return 1
		fi
	fi

	_ms_touched["$_dev_id"]=0
	_ms_msb["$_dev_id"]=0
	_ms_boot_warned["$_dev_id"]=0
	_ms_last_norm["$_dev_id"]=-1

	local _n=0 _min="${_ms_drv_led_min[$_model]:-0}" _max="${_ms_drv_led_max[$_model]:-23}"
	for (( _n = _min; _n <= _max; _n++ )); do
		_ms_led_cache["${_dev_id}:${_n}"]=0
	done
	return 0
}

# @description Reset ephemeral hardware latches on USB disconnect.
ctrl_surface_reset() {
	local _dev_id="$1"
	_ms_touched["$_dev_id"]=0
	_ms_msb["$_dev_id"]=0
	_ms_boot_warned["$_dev_id"]=0
	_ms_last_norm["$_dev_id"]=-1

	if [[ -n "${out_wfd:-}" ]]; then
		{ printf 'RESET\n' >&"$out_wfd"; } 2>/dev/null || true
	fi
}

# @description Blank surface LEDs synchronously before kernel sleep.
ctrl_surface_suspend() {
	local _dev_id="$1"
	local _model="${_ms_model[$_dev_id]:-}"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -n "$_model" && -n "$_port" ]] || return 0

	local _off_hex="${_ms_drv_suspend_hex[$_model]:-}"
	if [[ -n "$_off_hex" ]]; then
		AUDIO_SYNC_MIDI=1 _ms_midi_send "$_port" "$_off_hex" 2>/dev/null || true
	fi

	local _n=0 _min="${_ms_drv_led_min[$_model]:-0}" _max="${_ms_drv_led_max[$_model]:-23}"
	for (( _n = _min; _n <= _max; _n++ )); do
		_ms_led_cache["${_dev_id}:${_n}"]=0
	done
	_ms_touched["$_dev_id"]=0
	_ms_msb["$_dev_id"]=0
	return 0
}

# @description Re-initialize <dev_id> after system resume if attached.
ctrl_surface_resume() {
	local _dev_id="$1"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -n "$_port" ]] || return 0

	if ! aseqdump -l 2>/dev/null | grep -Fq "$_port"; then
		msg_warn "Surface ($_dev_id) not attached on resume:" "'$_port' (waiting for reconnect...)"
		return 0
	fi

	ctrl_surface_init "$_dev_id"
}

# @description Set raw LED note on <dev_id> applying driver bank bit-reversal and duplicate suppression.
ctrl_surface_set_led_note() {
	local _dev_id="$1" _note="$2" _on="${3:-0}"
	local _model="${_ms_model[$_dev_id]:-}"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -z "$_model" || -z "$_port" || -z "$_note" || "$_note" == *[!0-9]* ]] && return 0

	local _min="${_ms_drv_led_min[$_model]:-0}" _max="${_ms_drv_led_max[$_model]:-23}"
	(( _note < _min || _note > _max )) && return 0

	(( _on = _on ? 1 : 0 )) || true
	local _ckey="${_dev_id}:${_note}"
	[[ "${_ms_led_cache[$_ckey]:-}" == "$_on" ]] && return 0

	local _led_note="$_note"
	local _rev="${_ms_drv_led_bank_rev[$_model]:-0}"
	if (( _rev > 0 )); then
		local _mask=$(( _rev - 1 ))
		_led_note=$(( (_note & ~_mask) + (_mask - (_note & _mask)) ))
	fi

	local _status="${_ms_drv_led_status[$_model]:-A0}"
	local _note_hex="" _state_hex=""
	printf -v _note_hex "%02X" "$_led_note"
	printf -v _state_hex "%02X" "$_on"

	if _ms_midi_send "$_port" "$_status $_note_hex $_state_hex"; then
		_ms_led_cache["$_ckey"]=$_on
	else
		msg_warn "ctrl_surface_set_led_note failed ($_dev_id note=$_note)" "'$_port'"
	fi
}

# @description Convert normalized [0..1000000] value into motor fader MIDI hex bytes.
ctrl_surface_norm_to_fader_hex() {
	local -n _audio_ctrl_midi_surface_norm_to_fader_hex_out="$1"
	local _ms_model_name="$2" _ms_norm="$3"
	(( _ms_norm < 0 )) && _ms_norm=0
	(( _ms_norm > 1000000 )) && _ms_norm=1000000

	local _ms_max="${_ms_drv_fader_max[$_ms_model_name]:-1000}"
	local _ms_ch="${_ms_drv_fader_ch[$_ms_model_name]:-0}"
	local _ms_msb_cc="${_ms_drv_fader_msb_cc[$_ms_model_name]:-0}"
	local _ms_lsb_cc="${_ms_drv_fader_lsb_cc[$_ms_model_name]:-32}"

	local _ms_raw=$(( (_ms_norm * _ms_max + 500000) / 1000000 ))
	(( _ms_raw > _ms_max )) && _ms_raw=$_ms_max

	local _ms_msb_byte=$(( (_ms_raw >> 7) & 0x7F ))
	local _ms_lsb_byte=$(( _ms_raw & 0x7F ))
	local _ms_status=$(( 0xB0 + (_ms_ch & 0x0F) ))
	printf -v _audio_ctrl_midi_surface_norm_to_fader_hex_out "%02X %02X %02X %02X %02X %02X" \
		"$_ms_status" "$_ms_msb_cc" "$_ms_msb_byte" "$_ms_status" "$_ms_lsb_cc" "$_ms_lsb_byte"
}

# @description Render upper-layer state feedback onto <dev_id> (motor fader or button LED).
ctrl_surface_feedback() {
	local _dev_id="$1" _ctrl_id="$2" _norm_val="$3"
	local _model="${_ms_model[$_dev_id]:-}"
	local _port="${_ms_port[$_dev_id]:-}"
	[[ -n "$_model" && -n "$_port" ]] || return 0

	if [[ "$_ctrl_id" == "fader" ]]; then
		(( ${_ms_touched[$_dev_id]:-0} )) && return 0
		local _hex=""
		ctrl_surface_norm_to_fader_hex _hex "$_model" "$_norm_val"

		local _thresh="${_ms_drv_fader_2pulse[$_model]:-0}"
		local _prev="${_ms_last_norm[$_dev_id]:--1}"
		local _delta=0
		if (( _prev >= 0 )); then
			_delta=$(( _norm_val - _prev ))
			(( _delta < 0 )) && _delta=$(( -_delta ))
		fi

		if (( _thresh > 0 && (_prev < 0 || _delta > _thresh) )); then
			local _mid=$(( _prev >= 0 ? (_prev + _norm_val) / 2 : _norm_val ))
			local _mid_hex=""
			ctrl_surface_norm_to_fader_hex _mid_hex "$_model" "$_mid"
			_ms_midi_send "$_port" "$_mid_hex $_hex" || true
		else
			_ms_midi_send "$_port" "$_hex" || true
		fi

		_ms_last_norm["$_dev_id"]="$_norm_val"
		return 0
	fi

	local _note_num="${_ms_drv_ctrl_to_note[${_model}:${_ctrl_id}]:-}"
	if [[ -n "$_note_num" ]]; then
		local _state=$(( _norm_val > 0 ? 1 : 0 ))
		ctrl_surface_set_led_note "$_dev_id" "$_note_num" "$_state"
	fi
	return 0
}

# @description Parse one raw aseqdump line for <dev_id> and emit normalized semantic events.
ctrl_surface_parse() {
	local _dev_id="$1" _payload="$2"
	local _model="${_ms_model[$_dev_id]:-}"
	[[ -n "$_model" ]] || return 0

	local _src="" _ev="" _sub="" _ch="" _k1="" _arg1="" _k2="" _arg2=""
	read -r _src _ev _sub _ch _k1 _arg1 _k2 _arg2 <<< "$_payload"
	(( ${DEBUG:-0} > 0 )) && msg_debug "[CTRL:$_dev_id -> FOB]" "$_src | $_ev | $_sub | $_arg1 | $_arg2"

	local _n1="${_arg1%,}"

	# 1. Boot-mode warning detection (e.g. HUI CC 15 / CC 47)
	if [[ "$_ev" == "Control" && "$_sub" == "change" ]]; then
		local _wccs="${_ms_drv_boot_warn_ccs[$_model]:-}"
		if [[ -n "$_wccs" && "$_wccs" == *",${_n1},"* ]]; then
			if (( ${_ms_boot_warned[$_dev_id]:-0} == 0 )); then
				_ms_boot_warned["$_dev_id"]=1
				msg_warn "Surface ($_dev_id:$_model) boot mode:" "${_ms_drv_boot_warn_msg[$_model]:-}"
			fi
			return 0
		fi
	fi

	# 2. Capacitive fader touch sensor
	local _tev="${_ms_drv_touch_ev[$_model]:-}"
	local _tfb="${_ms_drv_touch_fb_note[$_model]:-}"
	if [[ ( -n "$_tev" && "${_ev}:${_sub}:${_n1}" == "$_tev" ) || ( -n "$_tfb" && "$_ev" == "Note" && "$_n1" == "$_tfb" ) ]]; then
		if [[ "$_sub" != "off" && "${_arg2:-0}" =~ ^[0-9]+$ ]] && (( _arg2 > 0 )); then
			_ms_touched["$_dev_id"]=1
		else
			_ms_touched["$_dev_id"]=0
		fi
		fob_on_ctrl_event "$_dev_id" "fader_touch" "gate" "${_ms_touched[$_dev_id]}"
		return 0
	fi

	# 3. Multi-byte fader CC pair (MSB + LSB -> 0..1000000)
	if [[ "$_ev" == "Control" && "$_sub" == "change" ]]; then
		local _msb_cc="${_ms_drv_fader_msb_cc[$_model]:-0}"
		local _lsb_cc="${_ms_drv_fader_lsb_cc[$_model]:-32}"
		if [[ "$_n1" == "$_msb_cc" && "${_arg2:-}" =~ ^[0-9]+$ ]]; then
			_ms_msb["$_dev_id"]="$_arg2"
		elif [[ "$_n1" == "$_lsb_cc" && "${_arg2:-}" =~ ^[0-9]+$ ]]; then
			(( ${_ms_touched[$_dev_id]:-0} == 0 )) && return 0
			local _msb="${_ms_msb[$_dev_id]:-0}"
			local _shl="${_ms_drv_fader_shift[$_model]:-3}"
			local _shr="${_ms_drv_fader_rshift[$_model]:-4}"
			local _max="${_ms_drv_fader_max[$_model]:-1000}"
			local _raw=$(( (_msb << _shl) | (_arg2 >> _shr) ))
			(( _raw > _max )) && _raw=$_max
			local _norm=$(( (_raw * 1000000 + (_max / 2)) / _max ))
			_ms_last_norm["$_dev_id"]="$_norm"
			fob_on_ctrl_event "$_dev_id" "fader" "abs" "$(( _norm ))"
		fi
		return 0
	fi

	# 4. Rotary encoder (Pitch bend -> -1 / +1; handles `0, value N` and `0, N`)
	if [[ "$_ev" == "Pitch" && "$_sub" == "bend" ]]; then
		local _pb="${_arg1:-}"
		[[ "$_k1" =~ ^-?[0-9]+$ ]] && _pb="$_k1"
		[[ "$_pb" =~ ^-?[0-9]+$ ]] || return 0
		local _dir=0
		if (( _pb > 0 )); then
			_dir=1
		elif (( _pb < 0 )); then
			_dir=-1
		else
			return 0
		fi
		[[ "${_ms_drv_pan_invert[$_model]:-0}" == "1" ]] && _dir=$(( -_dir ))
		fob_on_ctrl_event "$_dev_id" "pan_encoder" "rel" "$_dir"
		return 0
	fi

	# 5. Physical buttons (Polyphonic aftertouch or Note on/off)
	local _state=0
	if [[ "$_ev" == "Polyphonic" && "$_sub" == "aftertouch" ]]; then
		[[ "$_n1" =~ ^[0-9]+$ ]] || return 0
		(( ${_arg2:-0} > 0 )) && _state=1
	elif [[ "$_ev" == "Note" && ( "$_sub" == "on" || "$_sub" == "off" ) ]]; then
		[[ "$_n1" =~ ^[0-9]+$ ]] || return 0
		[[ "$_sub" == "on" ]] && (( ${_arg2:-0} > 0 )) && _state=1
	else
		return 0
	fi

	local _ctrl_id="${_ms_drv_note_to_ctrl[${_model}:${_n1}]:-}"
	if [[ -z "$_ctrl_id" ]]; then
		msg_warn "Unmapped surface ($_dev_id:$_model) note:" "$_n1 (state=$_state)"
		return 0
	fi

	fob_on_ctrl_event "$_dev_id" "$_ctrl_id" "btn" "$_state"
	return 0
}
