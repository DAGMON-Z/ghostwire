#!/usr/bin/env python3
"""Tiny DNS server for the lab's fake internet (standard library only).

  python3 test/lab-dns.py LISTEN_IP name=ip [name=ip ...]

Answers A records for the given names, an empty answer for AAAA (like the real
profiles, which ask for IPv4 only), and NXDOMAIN for everything else.
"""
import socket
import struct
import sys


def parse_name(data: bytes, i: int) -> tuple[str, int]:
    labels = []
    while data[i]:
        n = data[i]
        labels.append(data[i + 1:i + 1 + n].decode())
        i += 1 + n
    return ".".join(labels).lower(), i + 1


def main() -> None:
    listen, records = sys.argv[1], dict(a.split("=", 1) for a in sys.argv[2:])
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((listen, 53))
    while True:
        data, addr = sock.recvfrom(1500)
        if len(data) < 12:
            continue
        qid, flags = struct.unpack("!HH", data[:4])
        name, end = parse_name(data, 12)
        qtype = struct.unpack("!H", data[end:end + 2])[0]
        question = data[12:end + 4]
        answer, rcode = b"", 0
        if name in records and qtype == 1:          # A
            answer = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 60, 4) + socket.inet_aton(records[name])
        elif name not in records:
            rcode = 3                                # NXDOMAIN
        header = struct.pack("!HHHHHH", qid, 0x8180 | (flags & 0x0100) | rcode, 1, 1 if answer else 0, 0, 0)
        sock.sendto(header + question + answer, addr)


if __name__ == "__main__":
    main()
