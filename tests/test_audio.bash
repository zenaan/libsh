#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/test_audio.bash
# @brief Unit and integration test suite for the LibSH unified audio control bridge (`fob`, `zudio`, `scale`, `surface`, `midi_surface`, `carla_osc`, `yaml`).

set -euo pipefail

_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
_tests_dir="${_self%/*}"

if [[ -z "${_LIBSH_FAST_TEST:-}" ]]; then
	# shellcheck source=/dev/null
	. "${_tests_dir}/../libsh.bash"
	# shellcheck source=tests/_test_helpers.bash
	. "${_tests_dir}/_test_helpers.bash"
fi
unset _self _tests_dir

libsh source core/msg core/yaml
libsh source audio/scale audio/audio audio/surface audio/ctrl/midi_surface audio/host/carla_osc

test_parse_args "$@"

TMP_SANDBOX="$(mktemp -d "${XDG_RUNTIME_DIR:-/dev/shm}/${USER}-test-audio.XXXXXX")"
if [[ -z "${_LIBSH_FAST_TEST:-}" ]]; then
	trap 'rm -rf -- "$TMP_SANDBOX"' EXIT
fi

# ---------------------------------------------------------------------------
# Test 1. Fixed-Point Scaling & Curve Math (lib/audio/scale.bash)
# ---------------------------------------------------------------------------
test_scale() {
	local norm=0 val="" cc=0

	scale_float_to_micros norm "-20.0"
	assert_eq "1a. scale: float_to_micros negative float" "-20000000" "$norm"

	scale_micros_to_float val -500000
	assert_eq "1b. scale: micros_to_float negative" "-0.500000" "$val"

	# Carla host volume: 0.0 .. 1.27 -> 0 .. 1000000
	scale_to_norm norm linear 0.0 1.27 "0.0"
	assert_eq "1c. scale: carla vol 0.0 -> 0" "0" "$norm"

	scale_to_norm norm linear 0.0 1.27 "1.27"
	assert_eq "1d. scale: carla vol 1.27 -> 1000000" "1000000" "$norm"

	scale_from_norm val linear 0.0 1.27 500000
	assert_eq "1e. scale: norm 500000 -> carla vol 0.635000" "0.635000" "$val"

	# Bipolar pan: -1.0 .. 1.0
	scale_to_norm norm linear -1.0 1.0 "0.0"
	assert_eq "1f. scale: pan 0.0 -> 500000" "500000" "$norm"

	scale_from_norm val linear -1.0 1.0 0
	assert_eq "1g. scale: norm 0 -> pan -1.000000" "-1.000000" "$val"

	# Bool with inversion
	scale_to_norm norm bool 0 1 "1" 1
	assert_eq "1h. scale: inverted bool 1 -> 0" "0" "$norm"

	scale_from_norm cc bool 0 1 0 1
	assert_eq "1i. scale: inverted bool norm 0 -> 1" "1" "$cc"

	# Enum quantization (5 buckets: 0..4)
	scale_to_norm norm enum_set 0 4 "1"
	assert_eq "1j. scale: enum_set idx 1 of 0..4 -> 250000" "250000" "$norm"

	scale_from_norm cc midi_7bit_enum 0 4 250000
	assert_eq "1k. scale: midi_7bit_enum idx 1 of 0..4 -> CC 25" "25" "$cc"

	scale_from_norm cc midi_7bit_enum 0 4 500000
	assert_eq "1l. scale: midi_7bit_enum idx 2 of 0..4 -> CC 51" "51" "$cc"
}

# ---------------------------------------------------------------------------
# Test 2. Three-Tier YAML Compiler & Schema Validation (lib/core/yaml.bash)
# ---------------------------------------------------------------------------
test_yaml_compiler() {
	local types="$LIBSH_HOME/lib/audio/types.yml"
	local defaults="$LIBSH_HOME/lib/audio/defaults.yml"
	local example="$LIBSH_HOME/etc/audio-example-config.yml"

	local rc=0
	yaml_lint "$types" "$defaults" "$example" || rc=$?
	assert_eq "2a. yaml: three-tier example config passes lint" "0" "$rc"

	local compiled="$TMP_SANDBOX/config.compiled.bash"
	yaml_load "$compiled" "$types" "$defaults" "$example"
	assert_eq "2b. yaml: YAML 1.1 'off' normalized to string" "off" "${CFG_SETTINGS[unassigned_button_led]}"
	assert_eq "2c. yaml: curve min/max inherited into shadow" "carla|Stereo Balance Control|param:0|vol.db_trim|-20.0|20.0|midi_cc|7|8|" "${CFG_SHADOW_BY_PARAM[master.vol:sbc_trim]}"

	# Invalid config must fail schema validation
	local bad_yml="$TMP_SANDBOX/bad.yml"
	cat >"$bad_yml" <<'EOF'
settings:
  unassigned_button_led: toggle
EOF
	rc=0
	yaml_lint "$types" "$defaults" "$bad_yml" >/dev/null 2>&1 || rc=$?
	assert_eq "2d. yaml: unassigned_button_led=toggle rejected" "1" "$(( rc != 0 ))"

	# Typo in top-level or nested key must fail schema validation
	local typo_yml="$TMP_SANDBOX/typo.yml"
	cat >"$typo_yml" <<'EOF'
bindigs:
  - { surface: fp1, control: btn_mute, param: master.mute, mode: toggle }
EOF
	rc=0
	yaml_lint "$types" "$defaults" "$typo_yml" >/dev/null 2>&1 || rc=$?
	assert_eq "2e. yaml: unknown top-level key 'bindigs' rejected" "1" "$(( rc != 0 ))"

	# Keyed bindings merge + reusable targets + default shadow syntax
	local dry_yml="$TMP_SANDBOX/dry_override.yml"
	cat >"$dry_yml" <<'EOF'
targets:
  custom_vol:
    host: carla
    plugin: "Stereo Balance Control"
    target: host.volume
    curve: vol.linear_carla
    out_transport: midi_cc
    midi_ch: 7
    midi_cc: 7
  custom_trim:
    host: carla
    plugin: "Stereo Balance Control"
    target: "param:0"
    curve: vol.db_trim
    out_transport: midi_cc
    midi_ch: 7
    midi_cc: 8

params:
  master.vol:
    shadows: [custom_vol, custom_trim]
    default: custom_trim

bindings:
  - { surface: fp1, layer: 0, control: btn_mute, mode: "off" }
EOF
	local dry_compiled="$TMP_SANDBOX/dry.compiled.bash"
	yaml_load "$dry_compiled" "$types" "$defaults" "$dry_yml"
	assert_eq "2f. yaml: reusable targets + default selects custom_trim" \
		"carla|Stereo Balance Control|param:0|vol.db_trim|-20.0|20.0|midi_cc|7|8|" \
		"${CFG_SHADOW_BY_PARAM[master.vol]}"
	assert_eq "2g. yaml: keyed binding merge preserves other default bindings" \
		"1" "$(( ${#CFG_BINDINGS[@]} > 5 ))"
}

# ---------------------------------------------------------------------------
# Test 3. Declarative MIDI Surface Driver Engine & FaderPort V1 Quirks
# ---------------------------------------------------------------------------
test_faderport_driver() {
	local -a _sent_midi=()
	_mock_midi_send() {
		_sent_midi+=("$1|$2")
		return 0
	}
	AUDIO_MIDI_SEND_FN="_mock_midi_send"

	local -a _ctrl_events=()
	fob_on_ctrl_event() {
		_ctrl_events+=("$1|$2|$3|$4")
	}

	ctrl_surface_bind "fp1" "faderport_v1" "MockFP1"
	ctrl_surface_bind "fp2" "faderport_v1" "MockFP2"
	ctrl_surface_init "fp1"
	ctrl_surface_init "fp2"

	# Fader movement ignored when untouched
	ctrl_surface_parse "fp1" "24:0 Control change 0, controller 0, value 4"
	ctrl_surface_parse "fp1" "24:0 Control change 0, controller 32, value 0"
	assert_eq "3a. fp1: fader movement ignored while untouched" "0" "${#_ctrl_events[@]}"

	# Touch gate + 10-bit fader on fp1 does not leak into fp2
	ctrl_surface_parse "fp1" "24:0 Polyphonic aftertouch 0, note 127, value 1"
	ctrl_surface_parse "fp1" "24:0 Control change 0, controller 0, value 62"
	ctrl_surface_parse "fp1" "24:0 Control change 0, controller 32, value 64"
	assert_eq "3b. fp1: touch gate on emitted" "fp1|fader_touch|gate|1" "${_ctrl_events[0]}"
	assert_eq "3c. fp1: 10-bit center (500) normalized to 500000" "fp1|fader|abs|500000" "${_ctrl_events[1]}"
	assert_eq "3d. fp2: state remains isolated from fp1" "0" "${_ms_touched[fp2]}"

	# Bank-reversed LED note (note 22 -> bank 16 + (7 - 6) = 17 -> 0x11)
	_sent_midi=()
	ctrl_surface_feedback "fp1" "btn_output" 1000000
	assert_eq "3e. fp1: btn_output LED maps to reversed note 0x11" "MockFP1|A0 11 01" "${_sent_midi[0]}"

	# Duplicate LED write suppressed
	ctrl_surface_feedback "fp1" "btn_output" 1000000
	assert_eq "3f. fp1: duplicate LED write suppressed" "1" "${#_sent_midi[@]}"

	# Two-pulse motor fader jump quirk when delta > 500000
	ctrl_surface_parse "fp1" "24:0 Polyphonic aftertouch 0, note 127, value 0"
	_ms_last_norm["fp1"]=0
	_sent_midi=()
	ctrl_surface_feedback "fp1" "fader" 1000000
	assert_eq "3g. fp1: large jump emits midpoint + target two-pulse drive" "MockFP1|B0 00 03 B0 20 74 B0 00 07 B0 20 68" "${_sent_midi[0]}"

	# Simulated system suspend & resume
	_ms_touched["fp1"]=1
	_sent_midi=()
	ctrl_surface_suspend "fp1"
	assert_eq "3h. fp1: suspend clears touched latch" "0" "${_ms_touched[fp1]}"
	assert_eq "3i. fp1: suspend resets LED cache" "0" "${_ms_led_cache[fp1:22]}"
	assert_eq "3j. fp1: suspend sends 24-LED off sequence" "1" "$(( ${#_sent_midi[@]} == 1 ))"

	# Resume when device was unplugged during sleep (mock aseqdump returning empty)
	aseqdump() { return 0; }
	_sent_midi=()
	ctrl_surface_resume "fp1" >/dev/null 2>&1
	assert_eq "3k. fp1: resume skips init when port unplugged" "0" "${#_sent_midi[@]}"

	# Resume when device is still attached (mock aseqdump listing MockFP1)
	aseqdump() { printf ' 24:0    MockFP1                 MockFP1 MIDI 1\n'; }
	_sent_midi=()
	ctrl_surface_resume "fp1"
	local _got_wake=0
	[[ "${_sent_midi[0]:-}" == "MockFP1|"* && "${_sent_midi[0]:-}" == *"F0 00 01 06 02 01 01 F7"* ]] && _got_wake=1
	assert_eq "3l. fp1: resume re-initializes Native Mode when attached" "1" "$_got_wake"

	# LEDs can re-light cleanly after resume without cache suppression
	_sent_midi=()
	ctrl_surface_feedback "fp1" "btn_output" 1000000
	assert_eq "3m. fp1: LEDs re-light cleanly after resume" "MockFP1|A0 11 01" "${_sent_midi[0]}"
	unset -f aseqdump
}

# ---------------------------------------------------------------------------
# Test 4. Carla OSC Host Adapter & .carxp Slot Resolution
# ---------------------------------------------------------------------------
test_carla_host() {
	local carxp="$TMP_SANDBOX/test.carxp"
	cat >"$carxp" <<'EOF'
<?xml version='1.0' encoding='UTF-8'?>
<CARLA-PROJECT VERSION='2.5'>
  <Plugin><Info><Name>LSP Compressor Stereo</Name></Info></Plugin>
  <Plugin><Info><Name>Stereo Balance Control</Name></Info></Plugin>
</CARLA-PROJECT>
EOF

	AUDIO_OSC_SEND_FN="true"
	host_carla_init "carla" "osc.tcp://127.0.0.1:22752" "osc.tcp://127.0.0.1:9752/" "$carxp"

	local slot=""
	host_carla_get_plugin_id slot "carla" "Stereo Balance Control"
	assert_eq "4a. carla: .carxp resolves Stereo Balance Control to slot 1" "1" "$slot"

	local -a _host_events=()
	fob_on_host_event() {
		_host_events+=("$1|$2|$3|$4")
	}

	host_carla_parse "carla" '0.0 /carla/cb iiiiffs 5 1 -4 0 0 0.635000 ""'
	host_carla_parse "carla" '0.0 /carla/cb iiiiffs 5 1 3 0 0 -0.250000 ""'
	assert_eq "4b. carla: op=5 p1=-4 mapped to host.volume" "carla|Stereo Balance Control|host.volume|0.635000" "${_host_events[0]}"
	assert_eq "4c. carla: op=5 p1=3 mapped to param:3" "carla|Stereo Balance Control|param:3|-0.250000" "${_host_events[1]}"

	# Live OSC probe against an ephemeral mock Carla TCP server
	local probe_port_file="$TMP_SANDBOX/mock_carla.port"
	python3 - "$probe_port_file" <<'PY' &
import socket, struct, sys, time

def osc_pad(b):
    return b + (b"\x00" * (4 - (len(b) % 4)))

def pack_cb(op, p1, p2, p3, p4, valf, sval):
    pkt = osc_pad(b"/carla/cb") + osc_pad(b",iiiiffs")
    pkt += struct.pack(">iiiiif", op, p1, p2, p3, p4, valf)
    pkt += osc_pad(sval.encode())
    return struct.pack(">I", len(pkt)) + pkt

def read_osc_str(buf, off):
    end = buf.find(b"\x00", off)
    if end < 0:
        return "", len(buf)
    return buf[off:end].decode("utf-8", errors="replace"), (end + 4) & ~3

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(("127.0.0.1", 0))
srv.listen(1)
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    fh.write(str(srv.getsockname()[1]))

conn, _ = srv.accept()
data = conn.recv(1024)
if len(data) > 4:
    pkt = data[4:]
    _, off = read_osc_str(pkt, 0)
    _, off = read_osc_str(pkt, off)
    lurl, _ = read_osc_str(pkt, off)
    lport = int(lurl.rstrip("/").split(":")[-1])
    with socket.create_connection(("127.0.0.1", lport), timeout=1.0) as cb:
        cb.sendall(pack_cb(1, 0, 0, 0, 0, 0.0, "Stereo Balance Control"))
        cb.sendall(pack_cb(5, 0, -4, 0, 0, 0.784000, ""))
        cb.sendall(pack_cb(7, 0, 0, 8, 0, 0.0, ""))
        cb.sendall(pack_cb(8, 0, 0, 6, 0, 0.0, ""))
time.sleep(0.1)
conn.close()
srv.close()
PY
	local mock_srv_pid=$!
	local _w=0
	while (( _w < 40 )) && [[ ! -s "$probe_port_file" ]]; do
		sleep 0.02
		(( ++_w ))
	done

	local mock_port=""
	mock_port="$(<"$probe_port_file")"
	local probe_out=""
	probe_out="$(host_carla_probe_live "osc.tcp://127.0.0.1:${mock_port}")"
	wait "$mock_srv_pid" 2>/dev/null || true

	local _got_plugin=0 _got_param=0 _got_midi=0
	[[ "$probe_out" == *$'PLUGIN\t0\tStereo Balance Control'* ]] && _got_plugin=1
	[[ "$probe_out" == *$'PARAM\t0\t-4\t0.784000'* ]] && _got_param=1
	[[ "$probe_out" == *$'MIDI_CC\t0\t0\t8'* && "$probe_out" == *$'MIDI_CH\t0\t0\t7'* ]] && _got_midi=1

	assert_eq "4d. carla probe: discovers live plugin slot & name" "1" "$_got_plugin"
	assert_eq "4e. carla probe: discovers live parameter float value" "1" "$_got_param"
	assert_eq "4f. carla probe: discovers live MIDI CC and 1-based channel" "1" "$_got_midi"
}

# ---------------------------------------------------------------------------
# Test 5. Surface Button State Machine & Chords (lib/audio/surface.bash)
# ---------------------------------------------------------------------------
test_surface_engine() {
	local -a _actions=()
	fob_exec_binding() {
		_actions+=("$1|$2|$3|$4|$5")
		return 0
	}
	SURFACE_TIMER_FN=""

	surface_reset "fp1"
	surface_on_event "fp1" "btn_mute" "btn" "1" "toggle"
	assert_eq "5a. surface: toggle button fires on press" "fp1|0|btn_mute|toggle|1" "${_actions[0]}"
	surface_on_event "fp1" "btn_mute" "btn" "0" "toggle"

	# Multi-button chord (btn_shift held + btn_output pressed)
	_actions=()
	surface_on_event "fp1" "btn_shift" "btn" "1" "layer_shift"
	surface_on_event "fp1" "btn_output" "btn" "1" "cycle"
	assert_eq "5b. surface: multi-button chord dispatched" "fp1|0|btn_shift+btn_output|combo|1" "${_actions[1]}"
}

# ---------------------------------------------------------------------------
# Test 6. zudio CLI Introspection & Option Parsing
# ---------------------------------------------------------------------------
test_zudio_cli() {
	local zudio_bin="$LIBSH_HOME/bin/zudio"
	[[ -x "$zudio_bin" ]] || return 0

	local out1="" out2="" out3="" rc=0 err_hint=""
	out1="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" ls -v curves surfaces 2>&1)" || rc=$?
	if (( rc != 0 )) && [[ -n "$out1" ]]; then
		err_hint=" ($out1)"
	fi
	assert_eq "6a. zudio: ls -v curves surfaces exits 0${err_hint}" "0" "$rc"

	out2="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" -v ls curves surfaces)"
	out3="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" ls curves surfaces -v)"
	assert_eq "6b. zudio: flag after subcommand matches flag before subcommand" "$out1" "$out2"
	assert_eq "6c. zudio: trailing flag matches leading flag" "$out1" "$out3"

	rc=0
	XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" volume 128 >/dev/null 2>&1 || rc=$?
	assert_eq "6d. zudio: out-of-range volume 128 rejected" "1" "$(( rc != 0 ))"

	local units_out=""
	units_out="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" volume --units)"
	local _has_units=0
	[[ "$units_out" == *"0..127"* && "$units_out" == *"0..100"* ]] && _has_units=1
	assert_eq "6e. zudio: volume --units lists valid units and ranges" "1" "$_has_units"

	rc=0
	XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" volume --units pct 105 >/dev/null 2>&1 || rc=$?
	assert_eq "6f. zudio: out-of-range percentage 105 rejected" "1" "$(( rc != 0 ))"
}

# ---------------------------------------------------------------------------
# Test 7. YAML Parameter Dispatch (`audio_set_param`) & `zudio` Live State Inspection
# ---------------------------------------------------------------------------
test_audio_param_dispatch() {
	local types="$LIBSH_HOME/lib/audio/types.yml"
	local defaults="$LIBSH_HOME/lib/audio/defaults.yml"
	local compiled="$TMP_SANDBOX/dispatch.compiled.bash"
	yaml_load "$compiled" "$types" "$defaults"

	local norm=0

	# 1. Range domain (master.vol: 0..127 -> 0..1000000)
	audio_parse_param_norm norm "master.vol" "80"
	assert_eq "7a. param_parse: master.vol 80 scales to 629921" "629921" "$norm"

	local rc=0
	audio_parse_param_norm norm "master.vol" "128" >/dev/null 2>&1 || rc=$?
	assert_eq "7b. param_parse: out-of-range 128 rejected" "1" "$(( rc != 0 ))"

	# 2. Bool domain (master.mute: on, off, toggle with current norm)
	audio_parse_param_norm norm "master.mute" "on" 0
	assert_eq "7c. param_parse: master.mute on -> 1000000" "1000000" "$norm"

	audio_parse_param_norm norm "master.mute" "toggle" 1000000
	assert_eq "7d. param_parse: master.mute toggle flips 1000000 -> 0" "0" "$norm"

	audio_parse_param_norm norm "master.mute" "toggle" 0
	assert_eq "7e. param_parse: master.mute toggle flips 0 -> 1000000" "1000000" "$norm"

	rc=0
	audio_parse_param_norm norm "master.mute" "maybe" 0 >/dev/null 2>&1 || rc=$?
	assert_eq "7f. param_parse: invalid bool value rejected" "1" "$(( rc != 0 ))"

	# 3. Enum domain (routing.abx: 0..4)
	audio_parse_param_norm norm "routing.abx" "2"
	assert_eq "7g. param_parse: routing.abx 2 -> 400000" "400000" "$norm"

	rc=0
	audio_parse_param_norm norm "no.such.param" "1" >/dev/null 2>&1 || rc=$?
	assert_eq "7h. param_parse: unknown parameter rejected" "1" "$(( rc != 0 ))"

	unset -f _fob_apply_param

	# 4. zudio live state inspection (`get`, `<param_id>`, `status`) against state.env
	local zudio_bin="$LIBSH_HOME/bin/zudio"
	[[ -x "$zudio_bin" ]] || return 0

	local mock_state_dir="$TMP_SANDBOX/${USER:-$(id -un)}-fob"
	mkdir -p -- "$mock_state_dir"
	cat > "$mock_state_dir/state.env" <<'EOF'
STATE[master.vol]=629921
STATE[master.pan]=500000
STATE[master.mute]=1000000
STATE[routing.abx]=500000
STATE[fx.comp1]=0
ACTIVE_SHADOW[master.vol]=host_vol
ACTIVE_SHADOW[master.pan]=default
ACTIVE_SHADOW[master.mute]=default
ACTIVE_SHADOW[routing.abx]=default
ACTIVE_SHADOW[fx.comp1]=default
EOF

	local get_all="" get_pct="" top_pan="" st_out=""
	get_all="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" get master.vol)"
	assert_contains "7i. zudio get: master.vol reports cc=80" "cc=80" "$get_all"
	assert_contains "7j. zudio get: master.vol reports pct=62.9921%" "pct=62.9921%" "$get_all"
	assert_contains "7k. zudio get: master.vol reports norm=629921" "norm=629921" "$get_all"

	get_pct="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" get master.vol -u pct)"
	assert_eq "zudio get -u pct: returns single unit value 62.9921%" "62.9921%" "$get_pct"

	top_pan="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" master.pan 2>&1)"
	assert_contains "7l. zudio <param_id>: master.pan reports bipolar=0" "bipolar=0" "$top_pan"

	st_out="$(XDG_RUNTIME_DIR="$TMP_SANDBOX" "$zudio_bin" status 2>&1)"
	assert_contains "7m. zudio status: reports daemon STOPPED when no lock held" "STOPPED" "$st_out"
	assert_contains "7n. zudio status: includes master.vol state" "master.vol" "$st_out"
	assert_contains "7o. zudio status: includes master.mute state=on" "state=on" "$st_out"
}

test_scale
test_yaml_compiler
test_faderport_driver
test_carla_host
test_surface_engine
test_zudio_cli
test_audio_param_dispatch

# ---------------------------------------------------------------------------
test_summary
