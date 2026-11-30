#!/usr/bin/env python3
"""Synthesise a pcap of the traffic we actually care about at church, so the
capture-mode parser can be tested against real `tcpdump -x` output without root
and without the Hog.

  * universe 21 broadcast from a console at 10.0.0.5  (Hog -> Resolume)
  * an ArtPoll from the same console
  * universes 0-4 unicast from 10.0.0.23 to 10.0.0.78-82
    (Resolume -> PCL Pixel Stix: the traffic Listen mode can never see)
"""
import math
import struct
import sys


def art_dmx(universe, seq, phase):
    sub, net = universe & 0xFF, (universe >> 8) & 0x7F
    head = b"Art-Net\0" + struct.pack("<H", 0x5000) + struct.pack(">H", 14)
    head += bytes([seq, 0, sub, net]) + struct.pack(">H", 512)
    data = bytearray(512)
    for channel in range(24):
        data[channel] = int((math.sin(phase + channel * 0.4) + 1) / 2 * 255)
    data[9] = (seq * 3) & 0xFF
    return head + bytes(data)


def art_poll():
    return b"Art-Net\0" + struct.pack("<H", 0x2000) + struct.pack(">H", 14) + bytes([2, 0])


def ipv4_udp(src, dst, sport, dport, payload):
    udp = struct.pack(">HHHH", sport, dport, 8 + len(payload), 0) + payload
    ip = struct.pack(">BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 0x1234, 0x4000, 64, 17, 0,
                     bytes(int(x) for x in src.split(".")),
                     bytes(int(x) for x in dst.split(".")))
    total = sum(struct.unpack(">10H", ip))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    ip = ip[:10] + struct.pack(">H", ~total & 0xFFFF) + ip[12:]
    ethernet = bytes.fromhex("001122334455") + bytes.fromhex("66778899aabb") + b"\x08\x00"
    return ethernet + ip + udp


frames = [("10.0.0.5", "10.0.0.255", art_dmx(21, 7, 0.5)),
          ("10.0.0.5", "10.0.0.255", art_poll())]
for index, processor in enumerate(["10.0.0.78", "10.0.0.79", "10.0.0.80",
                                   "10.0.0.81", "10.0.0.82"]):
    frames.append(("10.0.0.23", processor, art_dmx(index, 11 + index, 1.0 + index)))

with open(sys.argv[1], "wb") as out:
    out.write(struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 1))
    for number, (src, dst, payload) in enumerate(frames):
        packet = ipv4_udp(src, dst, 6454, 6454, payload)
        out.write(struct.pack("<IIII", 1700000000 + number, number * 1000,
                              len(packet), len(packet)))
        out.write(packet)
print(f"wrote {sys.argv[1]} with {len(frames)} frames")
