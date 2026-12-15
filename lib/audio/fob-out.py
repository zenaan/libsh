import ctypes, os, select, socket, struct, sys
from urllib.parse import urlparse

asound = ctypes.CDLL("libasound.so.2")

SND_SEQ_OPEN_OUTPUT = 1
SND_SEQ_NONBLOCK = 1
SND_SEQ_PORT_CAP_READ = 1 << 0
SND_SEQ_PORT_CAP_SUBS_READ = 1 << 1
SND_SEQ_PORT_TYPE_MIDI_GENERIC = 1 << 1
SND_SEQ_PORT_TYPE_APPLICATION = 1 << 20
SND_SEQ_EVENT_NOTEON = 6
SND_SEQ_EVENT_NOTEOFF = 7
SND_SEQ_EVENT_CONTROLLER = 10
SND_SEQ_EVENT_PGMCHANGE = 11
SND_SEQ_EVENT_CHANPRESS = 12
SND_SEQ_EVENT_PITCHBEND = 13
SND_SEQ_EVENT_SYSEX = 130
SND_SEQ_ADDRESS_SUBSCRIBERS = 254
SND_SEQ_QUEUE_DIRECT = 253

class snd_seq_addr_t(ctypes.Structure):
    _fields_ = [("client", ctypes.c_ubyte), ("port", ctypes.c_ubyte)]

class snd_seq_connect_t(ctypes.Structure):
    _fields_ = [("sender", snd_seq_addr_t), ("dest", snd_seq_addr_t)]

class snd_seq_ev_note_t(ctypes.Structure):
    _fields_ = [
        ("channel", ctypes.c_ubyte), ("note", ctypes.c_ubyte),
        ("velocity", ctypes.c_ubyte), ("off_velocity", ctypes.c_ubyte),
        ("duration", ctypes.c_uint),
    ]

class snd_seq_ev_ctrl_t(ctypes.Structure):
    _fields_ = [
        ("channel", ctypes.c_ubyte), ("unused1", ctypes.c_ubyte),
        ("unused2", ctypes.c_ubyte), ("unused3", ctypes.c_ubyte),
        ("param", ctypes.c_uint), ("value", ctypes.c_int),
    ]

class snd_seq_ev_ext_t(ctypes.Structure):
    _pack_ = 4
    _fields_ = [("len", ctypes.c_uint), ("ptr", ctypes.c_void_p)]

class snd_seq_ev_data_t(ctypes.Union):
    _fields_ = [
        ("note", snd_seq_ev_note_t),
        ("control", snd_seq_ev_ctrl_t),
        ("ext", snd_seq_ev_ext_t),
        ("raw8", ctypes.c_ubyte * 12),
    ]

class snd_seq_event_t(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_ubyte), ("flags", ctypes.c_ubyte),
        ("tag", ctypes.c_ubyte), ("queue", ctypes.c_ubyte),
        ("time", ctypes.c_uint64),
        ("source", snd_seq_addr_t), ("dest", snd_seq_addr_t),
        ("data", snd_seq_ev_data_t),
    ]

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
asound.snd_seq_event_output.argtypes = [ctypes.c_void_p, ctypes.POINTER(snd_seq_event_t)]
asound.snd_seq_drain_output.argtypes = [ctypes.c_void_p]

seq = ctypes.c_void_p()
if asound.snd_seq_open(ctypes.byref(seq), b"default", SND_SEQ_OPEN_OUTPUT, 0) < 0:
    sys.exit(1)
asound.snd_seq_set_client_name(seq, b"fob-out")
my_client = asound.snd_seq_client_id(seq)
my_port = asound.snd_seq_create_simple_port(
    seq, b"out",
    SND_SEQ_PORT_CAP_READ | SND_SEQ_PORT_CAP_SUBS_READ,
    SND_SEQ_PORT_TYPE_MIDI_GENERIC | SND_SEQ_PORT_TYPE_APPLICATION,
)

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
        import time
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
    i = 0
    n = len(raw)
    while i < n:
        ev = snd_seq_event_t()
        ev.source = snd_seq_addr_t(my_client, my_port)
        ev.dest = snd_seq_addr_t(addr[0], addr[1])
        ev.queue = SND_SEQ_QUEUE_DIRECT
        b0 = raw[i]
        if b0 == 0xF0:
            end = raw.find(b"\xF7", i)
            if end == -1:
                break
            sysex = raw[i : end + 1]
            buf = ctypes.create_string_buffer(sysex, len(sysex))
            ev.type = SND_SEQ_EVENT_SYSEX
            ev.flags = 4  # SND_SEQ_EVENT_LENGTH_VARIABLE
            ev.data.ext.len = len(sysex)
            ev.data.ext.ptr = ctypes.cast(buf, ctypes.c_void_p).value
            asound.snd_seq_event_output(seq, ctypes.byref(ev))
            if asound.snd_seq_drain_output(seq) < 0:
                clear_subscriptions()
                return
            i = end + 1
            continue
        status = b0 & 0xF0
        ch = b0 & 0x0F
        if status == 0x90 and i + 2 < n:
            ev.type = SND_SEQ_EVENT_NOTEON
            ev.data.note.channel = ch
            ev.data.note.note = raw[i + 1]
            ev.data.note.velocity = raw[i + 2]
            i += 3
        elif status == 0x80 and i + 2 < n:
            ev.type = SND_SEQ_EVENT_NOTEOFF
            ev.data.note.channel = ch
            ev.data.note.note = raw[i + 1]
            ev.data.note.velocity = raw[i + 2]
            i += 3
        elif status == 0xA0 and i + 2 < n:
            # FaderPort LEDs use Polyphonic Key Pressure (0xA0)
            ev.type = 8  # SND_SEQ_EVENT_KEYPRESS
            ev.data.note.channel = ch
            ev.data.note.note = raw[i + 1]
            ev.data.note.velocity = raw[i + 2]
            i += 3
        elif status == 0xB0 and i + 2 < n:
            ev.type = SND_SEQ_EVENT_CONTROLLER
            ev.data.control.channel = ch
            ev.data.control.param = raw[i + 1]
            ev.data.control.value = raw[i + 2]
            i += 3
        elif status == 0xC0 and i + 1 < n:
            ev.type = SND_SEQ_EVENT_PGMCHANGE
            ev.data.control.channel = ch
            ev.data.control.value = raw[i + 1]
            i += 2
        elif status == 0xD0 and i + 1 < n:
            ev.type = SND_SEQ_EVENT_CHANPRESS
            ev.data.control.channel = ch
            ev.data.control.value = raw[i + 1]
            i += 2
        elif status == 0xE0 and i + 2 < n:
            ev.type = SND_SEQ_EVENT_PITCHBEND
            ev.data.control.channel = ch
            ev.data.control.value = ((raw[i + 2] << 7) | raw[i + 1]) - 8192
            i += 3
        else:
            i += 1
            continue
        asound.snd_seq_event_output(seq, ctypes.byref(ev))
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

for raw_line in sys.stdin:
    line = raw_line.rstrip("\n")
    if not line:
        continue
    if line == "QUIT":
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
