"""Builder/decoder for the Aroma-Link diffuser's MQTT 'bus' messages (see PROTOCOL.md). Standard library only."""
from functools import reduce

def _xor(bs): return reduce(lambda a, c: a ^ c, bs, 0)

def inner_frame(mac_hex, cmd, param, data=b'', device_to_server=False):
    """cmd is 'W' (write), 'R' (read) or 'S' (status). Returns the raw inner frame bytes."""
    head = bytes([0xAA, 0xCA if device_to_server else 0xAC, 1 if device_to_server else 0]) + bytes.fromhex(mac_hex) + b'\x00'
    body = head + bytes([ord(cmd), param]) + len(data).to_bytes(2, 'little') + data
    return body + bytes([_xor(body), 0xEE])

def outer_message(inner, counter, device_to_server=False):
    text = (b'$' if device_to_server else b'#') + inner.hex().upper().encode()
    after_chk = counter.to_bytes(2, 'big') + b'\x00' + text
    return b'\xaa\xaa' + (1 + len(after_chk)).to_bytes(2, 'big') + bytes([sum(after_chk) & 0xFF]) + after_chk

def decode(payload):
    """Decode an outer message; returns dict or None if it is not a bus message."""
    try:
        if payload[:2] != b'\xaa\xaa' or payload[8:9] not in (b'#', b'$'): return None
        text = payload[9:].decode(); inner = bytes.fromhex(text)
        dlen = int.from_bytes(inner[12:14], 'little')
        return dict(counter=int.from_bytes(payload[5:7], 'big'), to_server=payload[8:9] == b'$', mac=inner[3:9].hex(),
                    cmd=chr(inner[10]), param=inner[11], data=inner[14:14+dlen], ok=(_xor(inner[:-2]) == inner[-2]
                    and (sum(payload[5:]) & 0xFF) == payload[4]))
    except Exception:
        return None
