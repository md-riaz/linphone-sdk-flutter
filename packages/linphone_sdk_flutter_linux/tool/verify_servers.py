#!/usr/bin/env python3
"""The servers that verify_plugin.cc needs beyond plain UDP SIP: a TLS registrar
on port 25061 and a UDP TURN server on 127.0.0.7:25078. Both log to the given
directory. Run by verify_plugin.sh."""
import hashlib
import hmac
import os
import socket
import ssl
import struct
import subprocess
import sys
import threading

work = sys.argv[1]
TURN_USER, TURN_PASSWORD, REALM, NONCE = "host", "relay-secret", "turn.example.test", b"fixed"


def log(name, line):
    with open(os.path.join(work, name), "a") as out:
        out.write(line + "\n")


def certificates():
    """A CA of its own and a server certificate for the name localhost only."""
    def run(*args):
        subprocess.run(["openssl", *args], check=True, cwd=work, capture_output=True)
    run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem",
        "-days", "2", "-subj", "/CN=Test CA", "-addext", "basicConstraints=critical,CA:TRUE")
    run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "server.key", "-out", "server.csr",
        "-subj", "/CN=localhost")
    with open(os.path.join(work, "server.ext"), "w") as out:
        out.write("subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n")
    run("x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
        "-out", "server.pem", "-days", "2", "-extfile", "server.ext")


def answer(connection):
    """Answers every REGISTER on one TLS connection."""
    data = b""
    log("tls.log", "connection")
    while True:
        chunk = connection.recv(8192)
        if not chunk:
            return
        data += chunk
        while b"\r\n\r\n" in data:
            message, data = data.split(b"\r\n\r\n", 1)
            lines = message.decode(errors="replace").split("\r\n")
            if not lines[0].startswith("REGISTER "):
                continue
            log("tls.log", "register")
            copied = [line + (";tag=tls" if line.startswith("To:") else "") for line in lines[1:]
                      if line.split(":")[0] in ("Via", "From", "To", "Call-ID", "CSeq", "Contact")]
            reply = ["SIP/2.0 200 OK", *copied, "Expires: 3600", "Content-Length: 0", "", ""]
            connection.sendall("\r\n".join(reply).encode())


def serve_tls(listener, context):
    while True:
        raw, _ = listener.accept()

        def handle(raw=raw):
            try:
                with context.wrap_socket(raw, server_side=True) as connection:
                    answer(connection)
            except OSError as error:
                log("tls.log", "failed " + type(error).__name__)

        threading.Thread(target=handle, daemon=True).start()


# --- TURN (RFC 5766), just enough to hand out a relayed address ---------------

COOKIE = 0x2112A442


def attribute(kind, value):
    return struct.pack("!HH", kind, len(value)) + value + b"\0" * (-len(value) % 4)


def attributes(message):
    at = 20
    while at + 4 <= len(message):
        kind, length = struct.unpack_from("!HH", message, at)
        yield kind, message[at + 4:at + 4 + length], at
        at += 4 + length + (-length % 4)


def xor_address(port, host):
    packed = struct.unpack("!I", socket.inet_aton(host))[0]
    return struct.pack("!BBHI", 0, 1, port ^ (COOKIE >> 16), packed ^ COOKIE)


def build(kind, transaction, body, key=None):
    if key:
        header = struct.pack("!HHI", kind, len(body) + 24, COOKIE) + transaction
        body += attribute(0x0008, hmac.new(key, header + body, hashlib.sha1).digest())
    return struct.pack("!HHI", kind, len(body), COOKIE) + transaction + body


def serve_turn(server):
    key = hashlib.md5(f"{TURN_USER}:{REALM}:{TURN_PASSWORD}".encode()).digest()
    while True:
        message, source = server.recvfrom(4096)
        if len(message) < 20 or message[0] & 0xC0:
            continue
        kind, _, cookie = struct.unpack_from("!HHI", message)
        transaction = message[8:20]
        found = {k: (v, at) for k, v, at in attributes(message)}
        if kind == 0x0001:  # Binding.
            body = attribute(0x0020, xor_address(source[1], source[0]))
            server.sendto(build(0x0101, transaction, body), source)
            continue
        if kind & 0x0110:  # An indication or a response.
            continue
        signed = False
        user = found.get(0x0006, (b"",))[0].decode(errors="replace")
        if 0x0008 in found:
            value, at = found[0x0008]
            header = struct.pack("!HH", kind, at - 20 + 24) + message[4:20]
            signed = hmac.compare_digest(value, hmac.new(key, header + message[20:at], hashlib.sha1).digest())
        if not signed or user != TURN_USER:
            if 0x0008 in found:
                log("turn.log", "refused " + user)
            body = (attribute(0x0009, struct.pack("!HBB", 0, 4, 1) + b"Unauthorized")
                    + attribute(0x0014, REALM.encode()) + attribute(0x0015, NONCE))
            server.sendto(build(kind | 0x0110, transaction, body), source)
            continue
        body = b""
        if kind == 0x0003:  # Allocate.
            log("turn.log", "allocated " + user)
            body = (attribute(0x0016, xor_address(40000 + source[1] % 1000, "127.0.0.7"))
                    + attribute(0x0020, xor_address(source[1], source[0]))
                    + attribute(0x000D, struct.pack("!I", 600)))
        elif kind == 0x0004:  # Refresh.
            body = attribute(0x000D, found.get(0x000D, (struct.pack("!I", 600),))[0])
        server.sendto(build(kind | 0x0100, transaction, body, key), source)


certificates()
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(os.path.join(work, "server.pem"), os.path.join(work, "server.key"))
listener = socket.create_server(("127.0.0.1", 25061))
turn = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
turn.bind(("127.0.0.7", 25078))
threading.Thread(target=serve_tls, args=(listener, context), daemon=True).start()
log("servers.ready", "ready")
serve_turn(turn)
