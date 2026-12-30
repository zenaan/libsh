# SPDX-FileCopyrightText: 2026 Zenaan Harkness <queries@freedbms.net>
# SPDX-License-Identifier: GPL-3.0-or-later OR LGPL-3.0-or-later OR MIT

# @file lib/audio/fob-bridge.py
# @version 0.1.0
# @brief Persistent ALSA sequencer MIDI and Carla OSC outbound worker for fob.

import ctypes, os, signal, socket, struct, sys, time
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

try:
    for raw_line in sys.stdin:
        line = raw_line.rstrip("\n")
        if not line:
            continue
        if line == "QUIT":
            asound.snd_seq_sync_output_queue(seq)
            break
        if line == "RESET":
            clear_subscriptions()
            continue
        parts = line.split("\t")
        kind = parts[0]
        if kind == "MIDI" and len(parts) >= 3:
            send_midi_bytes(parts[1], parts[2])
        elif kind == "OSC" and len(parts) >= 3:
            send_osc(parts[1], parts[2], parts[3] if len(parts) > 3 else "", parts[4] if len(parts) > 4 else "")
except KeyboardInterrupt:
    pass
