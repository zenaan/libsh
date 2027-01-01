# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/fob-bridge.py
# @version 0.2.0
# @brief Persistent ALSA sequencer MIDI and bidirectional Carla OSC bridge worker for fob.
# @description Zero-CPU select() OSC TCP/UDP listener design.
#
# `oscdump` idles at ~0.8% cpu, keeping laptop fans running and preventing lower power usage.
#
# - Multiplex sys.stdin outbound commands and inbound osc.tcp/osc.udp sockets via select.select()
# - Decode OSC messages and #bundle frames into oscdump-compatible HOST lines on --mux-fd
# - Preserve full backward compatibility when invoked without --listen/--mux-fd (interim)

import ctypes, os, select, signal, socket, struct, sys, time
from urllib.parse import urlparse

# Ensure kernel sends SIGTERM to this worker if the parent bin/fob process dies
def _set_pdeathsig(parent_pid, sig=signal.SIGTERM):
    if sys.platform.startswith("linux"):
        try:
            libc = ctypes.CDLL("libc.so.6")
            libc.prctl(1, sig)  # PR_SET_PDEATHSIG = 1
            if os.getppid() != parent_pid:
                sys.exit(0)
        except OSError:
            pass

_set_pdeathsig(os.getppid())
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))

asound = ctypes.CDLL("libasound.so.2")

BRIDGE_PROTOCOL_VERSION = "1"

SND_SEQ_OPEN_OUTPUT = 1
SND_SEQ_PORT_CAP_READ = 1 << 0
SND_SEQ_PORT_CAP_SUBS_READ = 1 << 1
SND_SEQ_PORT_TYPE_MIDI_GENERIC = 1 << 1
SND_SEQ_PORT_TYPE_APPLICATION = 1 << 20
SND_SEQ_QUEUE_DIRECT = 253

class snd_seq_addr_t(ctypes.Structure):
    _fields_ = [("client", ctypes.c_ubyte), ("port", ctypes.c_ubyte)]

class snd_seq_connect_t(ctypes.Structure):
    _fields_ = [("sender", snd_seq_addr_t), ("dest", snd_seq_addr_t)]

asound.snd_seq_open.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_char_p, ctypes.c_int, ctypes.c_int]
asound.snd_seq_set_client_name.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
asound.snd_seq_client_id.argtypes = [ctypes.c_void_p]
asound.snd_seq_create_simple_port.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint, ctypes.c_uint]
asound.snd_seq_client_info_sizeof.restype = ctypes.c_size_t
asound.snd_seq_port_info_sizeof.restype = ctypes.c_size_t
asound.snd_seq_client_info_set_client.argtypes = [ctypes.c_void_p, ctypes.c_int]
asound.snd_seq_query_next_client.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
asound.snd_seq_client_info_get_client.argtypes = [ctypes.c_void_p]
asound.snd_seq_client_info_get_name.argtypes = [ctypes.c_void_p]
asound.snd_seq_client_info_get_name.restype = ctypes.c_char_p
asound.snd_seq_port_info_set_client.argtypes = [ctypes.c_void_p, ctypes.c_int]
asound.snd_seq_port_info_set_port.argtypes = [ctypes.c_void_p, ctypes.c_int]
asound.snd_seq_query_next_port.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
asound.snd_seq_port_info_get_port.argtypes = [ctypes.c_void_p]
asound.snd_seq_port_info_get_name.argtypes = [ctypes.c_void_p]
asound.snd_seq_port_info_get_name.restype = ctypes.c_char_p
asound.snd_seq_port_info_get_capability.argtypes = [ctypes.c_void_p]
asound.snd_seq_subscribe_port.argtypes = [ctypes.c_void_p, ctypes.POINTER(snd_seq_connect_t)]
asound.snd_seq_unsubscribe_port.argtypes = [ctypes.c_void_p, ctypes.POINTER(snd_seq_connect_t)]
asound.snd_seq_event_output.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
asound.snd_seq_drain_output.argtypes = [ctypes.c_void_p]
asound.snd_midi_event_new.argtypes = [ctypes.c_size_t, ctypes.POINTER(ctypes.c_void_p)]
asound.snd_midi_event_no_status.argtypes = [ctypes.c_void_p, ctypes.c_int]
asound.snd_midi_event_reset_encode.argtypes = [ctypes.c_void_p]
asound.snd_midi_event_encode.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_long, ctypes.c_void_p]
asound.snd_midi_event_encode.restype = ctypes.c_long

seq = ctypes.c_void_p()
if asound.snd_seq_open(ctypes.byref(seq), b"default", SND_SEQ_OPEN_OUTPUT, 0) < 0:
    sys.exit(1)
asound.snd_seq_set_client_name(seq, b"fob-bridge")
my_client = asound.snd_seq_client_id(seq)
my_port = asound.snd_seq_create_simple_port(
    seq, b"out",
    SND_SEQ_PORT_CAP_READ | SND_SEQ_PORT_CAP_SUBS_READ,
    SND_SEQ_PORT_TYPE_MIDI_GENERIC | SND_SEQ_PORT_TYPE_APPLICATION,
)

parser = ctypes.c_void_p()
if asound.snd_midi_event_new(256, ctypes.byref(parser)) < 0:
    sys.exit(1)
asound.snd_midi_event_no_status(parser, 1)

# 64-byte raw event buffer (larger than 32-byte snd_seq_event_t)
ev_buf = ctypes.create_string_buffer(64)

subscribed = set()

def clear_subscriptions():
    for addr in list(subscribed):
        sub = snd_seq_connect_t(snd_seq_addr_t(my_client, my_port), snd_seq_addr_t(addr[0], addr[1]))
        asound.snd_seq_unsubscribe_port(seq, ctypes.byref(sub))
    subscribed.clear()

def resolve_port(target):
    cinfo = ctypes.create_string_buffer(asound.snd_seq_client_info_sizeof())
    pinfo = ctypes.create_string_buffer(asound.snd_seq_port_info_sizeof())
    asound.snd_seq_client_info_set_client(cinfo, -1)
    while asound.snd_seq_query_next_client(seq, cinfo) >= 0:
        cid = asound.snd_seq_client_info_get_client(cinfo)
        if cid == my_client:
            continue
        cname = (asound.snd_seq_client_info_get_name(cinfo) or b"").decode("utf-8", "ignore")
        asound.snd_seq_port_info_set_client(pinfo, cid)
        asound.snd_seq_port_info_set_port(pinfo, -1)
        while asound.snd_seq_query_next_port(seq, pinfo) >= 0:
            pid = asound.snd_seq_port_info_get_port(pinfo)
            pname = (asound.snd_seq_port_info_get_name(pinfo) or b"").decode("utf-8", "ignore")
            cap = asound.snd_seq_port_info_get_capability(pinfo)
            if not (cap & (1 << 1)):  # SND_SEQ_PORT_CAP_WRITE
                continue
            full = f"{cname}:{pname}"
            if target == cname or target == f"{cid}:{pid}" or target in full:
                return (cid, pid)
    return None

def ensure_sub(target):
    addr = resolve_port(target)
    if not addr:
        for _ in range(10):
            time.sleep(0.05)
            addr = resolve_port(target)
            if addr:
                break
    if not addr:
        return None
    if addr not in subscribed:
        sub = snd_seq_connect_t(snd_seq_addr_t(my_client, my_port), snd_seq_addr_t(addr[0], addr[1]))
        if asound.snd_seq_subscribe_port(seq, ctypes.byref(sub)) >= 0:
            subscribed.add(addr)
        else:
            return None
    return addr

def send_midi_bytes(target, hex_str):
    addr = ensure_sub(target)
    if not addr:
        clear_subscriptions()
        addr = ensure_sub(target)
        if not addr:
            return

    raw = bytes(int(tok, 16) for tok in hex_str.split() if tok)
    if not raw:
        return

    asound.snd_midi_event_reset_encode(parser)
    offset = 0
    total = len(raw)
    while offset < total:
        ctypes.memset(ev_buf, 0, 64)
        chunk = ctypes.create_string_buffer(raw[offset:], total - offset)
        consumed = asound.snd_midi_event_encode(parser, chunk, total - offset, ev_buf)
        if consumed <= 0:
            break
        offset += consumed
        if ev_buf[0] != b"\xff":  # SND_SEQ_EVENT_NONE
            struct.pack_into("<B", ev_buf, 3, SND_SEQ_QUEUE_DIRECT)
            struct.pack_into("<BBBB", ev_buf, 12, my_client, my_port, addr[0], addr[1])
            asound.snd_seq_event_output(seq, ev_buf)

    if asound.snd_seq_drain_output(seq) < 0:
        clear_subscriptions()

def osc_pad(b):
    rem = 4 - (len(b) % 4)
    return b + (b"\x00" * rem)

def send_osc(url, path, types, arg):
    u = urlparse(url)
    host = u.hostname or "127.0.0.1"
    port = u.port or 22752
    pkt = osc_pad(path.encode("utf-8"))
    if types == "s":
        pkt += osc_pad(b",s") + osc_pad(arg.encode("utf-8"))
    elif types == "i":
        pkt += osc_pad(b",i") + struct.pack(">i", int(arg))
    elif types == "f":
        pkt += osc_pad(b",f") + struct.pack(">f", float(arg))
    else:
        pkt += osc_pad(b",")
    try:
        if u.scheme == "osc.tcp":
            with socket.create_connection((host, port), timeout=0.5) as s:
                s.sendall(struct.pack(">I", len(pkt)) + pkt)
        else:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.sendto(pkt, (host, port))
    except OSError:
        pass

def _osc_read_str(buf, offset):
    end = buf.find(b"\x00", offset)
    if end < 0:
        return None, len(buf)
    s = buf[offset:end].decode("utf-8", "replace")
    next_off = (end + 4) & ~3
    return s, next_off

def decode_osc_packet(pkt, out_lines):
    if not pkt:
        return
    if pkt.startswith(b"#bundle\x00"):
        # 8-byte "#bundle\0" + 8-byte timetag = 16-byte header
        off = 16
        n = len(pkt)
        while off + 4 <= n:
            elem_len = struct.unpack(">I", pkt[off:off + 4])[0]
            off += 4
            if elem_len <= 0 or off + elem_len > n:
                break
            decode_osc_packet(pkt[off:off + elem_len], out_lines)
            off += elem_len
        return

    path, off = _osc_read_str(pkt, 0)
    if not path or not path.startswith("/"):
        return
    tags, off = _osc_read_str(pkt, off)
    if tags is None:
        out_lines.append(path)
        return
    if tags.startswith(","):
        tags = tags[1:]

    args_fmt = []
    n = len(pkt)
    for t in tags:
        if t == "i":
            if off + 4 > n:
                break
            val = struct.unpack(">i", pkt[off:off + 4])[0]
            off += 4
            args_fmt.append(str(val))
        elif t == "f":
            if off + 4 > n:
                break
            val = struct.unpack(">f", pkt[off:off + 4])[0]
            off += 4
            args_fmt.append(f"{val:g}")
        elif t == "d":
            if off + 8 > n:
                break
            val = struct.unpack(">d", pkt[off:off + 8])[0]
            off += 8
            args_fmt.append(f"{val:g}")
        elif t == "h":
            if off + 8 > n:
                break
            val = struct.unpack(">q", pkt[off:off + 8])[0]
            off += 8
            args_fmt.append(str(val))
        elif t == "s" or t == "S":
            sval, off = _osc_read_str(pkt, off)
            if sval is None:
                break
            escaped = sval.replace("\\", "\\\\").replace('"', '\\"')
            args_fmt.append(f'"{escaped}"')
        elif t == "T":
            args_fmt.append("#T")
        elif t == "F":
            args_fmt.append("#F")
        elif t == "N":
            args_fmt.append("Nil")
        elif t == "I":
            args_fmt.append("Inf")
        elif t == "b":
            if off + 4 > n:
                break
            blen = struct.unpack(">I", pkt[off:off + 4])[0]
            off += 4 + ((blen + 3) & ~3)
            args_fmt.append(f"[{blen}B]")

    if tags:
        if args_fmt:
            out_lines.append(f"{path} {tags} {' '.join(args_fmt)}")
        else:
            out_lines.append(f"{path} {tags}")
    else:
        out_lines.append(path)

def emit_host_lines(mux_fd, lines):
    if mux_fd is None or not lines:
        return
    payload = "".join(f"HOST {ln}\n" for ln in lines).encode("utf-8")
    try:
        os.write(mux_fd, payload)
    except OSError:
        pass

def handle_stdin_line(line):
    if not line:
        return False
    if line == "QUIT":
        asound.snd_seq_sync_output_queue(seq)
        return True
    if line == "RESET":
        clear_subscriptions()
        return False
    parts = line.split("\t")
    kind = parts[0]
    if kind == "MIDI" and len(parts) >= 3:
        send_midi_bytes(parts[1], parts[2])
    elif kind == "OSC" and len(parts) >= 3:
        send_osc(parts[1], parts[2], parts[3] if len(parts) > 3 else "", parts[4] if len(parts) > 4 else "")
    return False

def parse_args(argv):
    listen_port = None
    mux_fd = None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--listen" and i + 1 < len(argv):
            val = argv[i + 1]
            if ":" in val:
                val = val.rstrip("/").rsplit(":", 1)[-1]
            listen_port = int(val)
            i += 2
        elif arg == "--mux-fd" and i + 1 < len(argv):
            mux_fd = int(argv[i + 1])
            i += 2
        else:
            i += 1
    return listen_port, mux_fd

def main():
    listen_port, mux_fd = parse_args(sys.argv[1:])

    tcp_srv = None
    udp_srv = None
    if listen_port is not None and listen_port > 0:
        tcp_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        tcp_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        tcp_srv.bind(("0.0.0.0", listen_port))
        tcp_srv.listen(8)
        tcp_srv.setblocking(False)

        udp_srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        udp_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        udp_srv.bind(("0.0.0.0", listen_port))
        udp_srv.setblocking(False)

    stdin_fd = sys.stdin.fileno()
    os.set_blocking(stdin_fd, False)
    stdin_buf = b""
    tcp_clients = {}  # sock -> bytearray buffer

    if mux_fd is not None:
        try:
            os.write(mux_fd, f"BRIDGE INIT {BRIDGE_PROTOCOL_VERSION}\n".encode("utf-8"))
        except OSError:
            pass

    try:
        while True:
            rlist = [stdin_fd]
            if tcp_srv is not None:
                rlist.append(tcp_srv)
            if udp_srv is not None:
                rlist.append(udp_srv)
            rlist.extend(tcp_clients.keys())

            try:
                readable, _, _ = select.select(rlist, [], [])
            except InterruptedError:
                continue

            for r in readable:
                if r == stdin_fd:
                    try:
                        chunk = os.read(stdin_fd, 4096)
                    except BlockingIOError:
                        continue
                    except OSError:
                        return
                    if not chunk:
                        # EOF on stdin -> drain remaining buffered line and exit
                        if stdin_buf:
                            handle_stdin_line(stdin_buf.decode("utf-8", "replace").rstrip("\r\n"))
                        return
                    stdin_buf += chunk
                    while b"\n" in stdin_buf:
                        raw_ln, stdin_buf = stdin_buf.split(b"\n", 1)
                        if handle_stdin_line(raw_ln.decode("utf-8", "replace").rstrip("\r")):
                            return

                elif r is tcp_srv:
                    try:
                        conn, _ = tcp_srv.accept()
                        conn.setblocking(False)
                        tcp_clients[conn] = bytearray()
                    except OSError:
                        pass

                elif r is udp_srv:
                    try:
                        pkt, _ = udp_srv.recvfrom(65535)
                        lines = []
                        decode_osc_packet(pkt, lines)
                        emit_host_lines(mux_fd, lines)
                    except OSError:
                        pass

                else:
                    # Accepted OSC-over-TCP client stream (length-prefixed >I frames)
                    buf = tcp_clients.get(r)
                    if buf is None:
                        continue
                    try:
                        data = r.recv(8192)
                    except BlockingIOError:
                        continue
                    except OSError:
                        data = b""
                    if not data:
                        tcp_clients.pop(r, None)
                        try:
                            r.close()
                        except OSError:
                            pass
                        continue
                    buf.extend(data)
                    lines = []
                    while len(buf) >= 4:
                        frame_len = struct.unpack(">I", buf[:4])[0]
                        if frame_len == 0:
                            del buf[:4]
                            continue
                        if frame_len > 1048576:
                            # Sanity guard against corrupt framing
                            buf.clear()
                            break
                        if len(buf) < 4 + frame_len:
                            break
                        pkt = bytes(buf[4:4 + frame_len])
                        del buf[:4 + frame_len]
                        decode_osc_packet(pkt, lines)
                    emit_host_lines(mux_fd, lines)

    except KeyboardInterrupt:
        pass
    finally:
        for c in list(tcp_clients.keys()):
            try:
                c.close()
            except OSError:
                pass
        if tcp_srv is not None:
            tcp_srv.close()
        if udp_srv is not None:
            udp_srv.close()

if __name__ == "__main__":
    main()
