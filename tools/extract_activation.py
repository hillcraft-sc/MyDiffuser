#!/usr/bin/env python3
"""Pull the vendor server's activation message out of a log written by tools/mqtt_fixup_proxy.py (pass-through mode).

Usage: extract_activation.py <proxy-log> [output-file]      (default output: activation.local.hex)

The activation message is the first LONG message the vendor's server sends on the device's `sys` topic after the diffuser connects
(about 77 bytes; the short 18-byte one means the diffuser is not registered with the vendor's cloud). It is issued for your device:
keep the output file private. The file is written readable only by you and the message itself is never printed."""
import os, re, sys

def main():
    if len(sys.argv) < 2: sys.exit(__doc__)
    out = sys.argv[2] if len(sys.argv) > 2 else "activation.local.hex"
    short = None
    for line in open(sys.argv[1], errors="replace"):
        m = re.match(r"\[[\d:]+\] broker->dev PUBLISH (\S+/sys) \((\d+)B\) ([0-9a-f]+)", line)
        if not m: continue
        size = int(m.group(2))
        if size > 60:
            fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            os.write(fd, (m.group(3) + "\n").encode()); os.close(fd)
            print(f"Saved the activation message ({len(m.group(3)) // 2} bytes of hex) to {out} (readable only by you).")
            print("Keep it private; do not commit or share it. Paste it into the bridge's activation_sys_hex setting.")
            return
        short = size
    if short is not None:
        sys.exit(f"Only a short ({short}-byte) sys message was seen. That is what the vendor server sends a diffuser it does not recognise: "
                 "run the vendor app's Wi-Fi setup again while the proxy is running, then retry.")
    sys.exit("No sys message from the vendor server found in that log. Was the diffuser connecting through the proxy?")

if __name__ == "__main__":
    main()
