#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file tests/test_audio-osc-bridge.bash

set -euo pipefail

# Locate project root relative to this test script
_self="${BASH_SOURCE[0]}"
[[ -L "$_self" ]] && _self="$(command readlink -f -- "$_self")"
[[ "$_self" != */* ]] && _self="./$_self"
_TESTS_DIR="${_self%/*}"
_PROJECT_DIR="${_TESTS_DIR}/.."
[[ "$_PROJECT_DIR" == -* ]] && _PROJECT_DIR="./$_PROJECT_DIR"
PROJECT_ROOT="$(unset CDPATH; builtin cd -P "$_PROJECT_DIR" >/dev/null 2>&1 && builtin printf '%s' "$PWD")"
# shellcheck source=tests/_test_helpers.bash
. "$_TESTS_DIR/_test_helpers.bash"
unset _self _TESTS_DIR _PROJECT_DIR

test_parse_args "$@"

if ! command -v python3 >/dev/null 2>&1; then
	printf 'SKIP: python3 not installed\n'
	exit 0
fi

# Skip gracefully if ALSA sequencer (/dev/snd/seq or libasound.so.2) is unavailable in container/CI
if ! python3 -c 'import ctypes; asound = ctypes.CDLL("libasound.so.2"); seq = ctypes.c_void_p(); assert asound.snd_seq_open(ctypes.byref(seq), b"default", 1, 0) >= 0' 2>/dev/null; then
	printf 'SKIP: ALSA sequencer not available in environment\n'
	exit 0
fi

SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/proj/lib/core" "$SANDBOX/proj/lib/audio/host"
cp "$PROJECT_ROOT/libsh.bash"                     "$SANDBOX/proj/"
cp "$PROJECT_ROOT/lib/core/msg.bash"              "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/trap.bash"             "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/core/event.bash"            "$SANDBOX/proj/lib/core/"
cp "$PROJECT_ROOT/lib/audio/fob-bridge.py"        "$SANDBOX/proj/lib/audio/"
cp "$PROJECT_ROOT/lib/audio/scale.bash"           "$SANDBOX/proj/lib/audio/"
cp "$PROJECT_ROOT/lib/audio/host/carla_osc.bash"  "$SANDBOX/proj/lib/audio/host/"

export LIBSH_HOME="$SANDBOX/proj"
unset LIBSH_PATH

run_bridge() {
	rc=0
	RUN_OUT="$({
		cat <<'EOF'
set -euo pipefail
. "$1/proj/libsh.bash"
libsh source core/msg core/trap core/event audio/host/carla_osc
EOF
		printf '%s\n' "$1"
	} | bash -s -- "$SANDBOX" 2>&1)" || rc=$?
}

printf 'Running audio/fob-bridge.py OSC listener test suite...\n'

# ---------------------------------------------------------------------------
# Test 1: osc.tcp messages (f, i, s) and #bundle frames decode into HOST lines & parse via host_carla_parse
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016
run_bridge '
	# Pick a free ephemeral TCP/UDP port
	port="$(python3 -c '\''import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'\'')"

	event_mux_open "$1"
	bridge_py="$(libsh locate audio/fob-bridge.py)"

	out_fifo="$1/out.fifo"
	mkfifo -m 600 "$out_fifo"
	exec {out_rfd}<>"$out_fifo"
	exec {out_wfd}>"$out_fifo"
	rm -f -- "$out_fifo"

	bridge_pid=""
	port=""
	for _ in {1..5}; do
		port="$(python3 -c '\''
import socket
for _ in range(20):
    st = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    su = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        st.bind(("127.0.0.1", 0))
        p = st.getsockname()[1]
        su.bind(("127.0.0.1", p))
        print(p)
        break
    except OSError:
        pass
    finally:
        st.close()
        su.close()
'\'')"
		[[ -n "$port" ]] || continue

		python3 -u "$bridge_py" "test:bridge" --listen "$port" --mux-fd "$EVENT_MUX_WFD" <&"$out_rfd" &
		bridge_pid=$!

		if python3 -c '\''
import socket, sys, time
port = int(sys.argv[1])
for _ in range(40):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.1):
            sys.exit(0)
    except OSError:
        time.sleep(0.02)
sys.exit(1)
'\'' "$port"; then
			break
		fi
		kill "$bridge_pid" 2>/dev/null || true
		wait "$bridge_pid" 2>/dev/null || true
		bridge_pid=""
	done
	[[ -n "$bridge_pid" ]] || exit 1
	exec {out_rfd}<&-

	# Send 3 OSC TCP messages (float param, string plugin name, and a #bundle with 2 messages) + 1 UDP message
	python3 -c '\''
import socket, struct, sys

def pad(b):
    return b + b"\x00" * (4 - (len(b) % 4))

def msg(path, tags, *args):
    pkt = pad(path.encode()) + pad(("," + tags).encode())
    for t, a in zip(tags, args):
        if t == "f":
            pkt += struct.pack(">f", float(a))
        elif t == "i":
            pkt += struct.pack(">i", int(a))
        elif t == "s":
            pkt += pad(a.encode())
    return pkt

port = int(sys.argv[1])
m1 = msg("/Carla/0/set_parameter_value", "if", 4, 1.0)
m2 = msg("/Carla/0/set_name", "s", "LSP Compressor Stereo")
b1 = msg("/Carla/1/set_parameter_value", "if", 3, 2.0)
b2 = msg("/Carla/2/set_volume", "f", 0.75)
bundle = b"#bundle\x00" + struct.pack(">Q", 1) + struct.pack(">I", len(b1)) + b1 + struct.pack(">I", len(b2)) + b2

with socket.create_connection(("127.0.0.1", port), timeout=1.0) as s:
    for frame in (m1, m2, bundle):
        s.sendall(struct.pack(">I", len(frame)) + frame)

m_udp = msg("/Carla/0/set_parameter_value", "if", 4, 0.0)
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as u:
    u.sendto(m_udp, ("127.0.0.1", port))
'\'' "$port"

	declare -a received=()
	tag="" payload=""
	while (( ${#received[@]} < 5 )); do
		IFS=" " read -r -t 2 tag payload <&"$EVENT_MUX_RFD"
		[[ "$tag" == "HOST" ]] && received+=("$payload")
	done

	# Verify host_carla_parse consumes the decoded lines without error
	parsed_events=""
	fob_on_host_event() {
		parsed_events+="${2}|${3}|${4};"
	}
	for ln in "${received[@]}"; do
		host_carla_parse "carla" "$ln"
	done

	printf "QUIT\n" >&"$out_wfd"
	exec {out_wfd}>&-
	wait "$bridge_pid" 2>/dev/null || true

	mapfile -t sorted < <(printf "%s\n" "${received[@]}" | LC_ALL=C sort)

	printf "count=%d\n" "${#sorted[@]}"
	printf "line0=%s\n" "${sorted[0]}"
	printf "line1=%s\n" "${sorted[1]}"
	printf "line2=%s\n" "${sorted[2]}"
	printf "line3=%s\n" "${sorted[3]}"
	printf "line4=%s\n" "${sorted[4]}"
'
assert_eq "1a. fob-bridge.py OSC listener test exits 0" "0" "$rc"
assert_eq "1b. TCP/UDP/bundle OSC messages decode cleanly into oscdump-compatible HOST lines" \
	$'count=5\nline0=/Carla/0/set_name s "LSP Compressor Stereo"\nline1=/Carla/0/set_parameter_value if 4 0\nline2=/Carla/0/set_parameter_value if 4 1\nline3=/Carla/1/set_parameter_value if 3 2\nline4=/Carla/2/set_volume f 0.75' \
	"$RUN_OUT"

# ---------------------------------------------------------------------------
test_summary
