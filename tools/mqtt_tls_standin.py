#!/usr/bin/env python3
"""A tiny MQTT 3.1.1 broker over TLS (standard library only), for testing the app's encrypted connection.
It accepts any login, answers CONNECT, SUBSCRIBE and PING, and does nothing else. NOT a real broker: use it only on your own machine.

Usage: mqtt_tls_standin.py <certificate.pem> <private-key.pem> [port]      (default port 8883)
"""
import socket, ssl, sys, threading

def read_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk: raise EOFError
        data += chunk
    return data

def read_packet(sock):
    first = read_exact(sock, 1)[0]
    length, shift = 0, 0
    while True:
        b = read_exact(sock, 1)[0]
        length |= (b & 0x7F) << shift
        if not b & 0x80: break
        shift += 7
    return first, read_exact(sock, length)

def serve(conn):
    try:
        while True:
            first, body = read_packet(conn)
            kind = first >> 4
            if kind == 1: conn.sendall(bytes([0x20, 2, 0, 0]))                                 # CONNECT -> CONNACK accepted
            elif kind == 8: conn.sendall(bytes([0x90, 3]) + body[:2] + bytes([0]))               # SUBSCRIBE -> SUBACK
            elif kind == 12: conn.sendall(bytes([0xD0, 0]))                                      # PINGREQ -> PINGRESP
            elif kind == 14: return                                                              # DISCONNECT
    except (EOFError, OSError, ssl.SSLError):
        pass
    finally:
        conn.close()

def main():
    cert, key = sys.argv[1], sys.argv[2]
    port = int(sys.argv[3]) if len(sys.argv) > 3 else 8883
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, key)
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(("127.0.0.1", port)); srv.listen(8)
    print(f"TLS stand-in broker on 127.0.0.1:{port}", flush=True)
    while True:
        raw, _ = srv.accept()
        try: conn = ctx.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError): raw.close(); continue            # a client that rejects our certificate ends up here
        threading.Thread(target=serve, args=(conn,), daemon=True).start()

if __name__ == "__main__": main()
