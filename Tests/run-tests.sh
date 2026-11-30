#!/bin/bash
# Build and run the offline checks. No root, no hardware, no Xcode UI.
#
#   ./Tests/run-tests.sh
#
# Quit Art-Net Monitor first: ListenTest binds UDP 6454, and macOS hands a
# unicast datagram on a shared port to only one socket.
set -uo pipefail
cd "$(dirname "$0")/.."
SRC="Art-Net Monitor"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ENGINE=("$SRC/ArtNet.swift" "$SRC/CaptureEngine.swift" "$SRC/CaptureSource.swift"
        "$SRC/UDPListener.swift" "$SRC/PktapCapture.swift" "$SRC/TestPacketSender.swift")

fail=0
run() {
  local name="$1"; shift
  echo "=== $name ==="
  if swiftc -swift-version 6 -O -o "$WORK/$name" "$@" 2>"$WORK/$name.build"; then
    if "$WORK/$name" "${EXTRA:-}"; then :; else fail=1; fi
  else
    echo "BUILD FAILED"; cat "$WORK/$name.build"; fail=1
  fi
  echo
}

# Real tcpdump text, produced from a pcap we synthesise — reading a file needs
# no root, so this exercises the parser against genuine tcpdump formatting.
python3 -I Tests/make-pcap.py "$WORK/artnet.pcap" >/dev/null
/usr/sbin/tcpdump -r "$WORK/artnet.pcap" -n -l -x -s 0 'udp port 6454' \
  > "$WORK/tcpdump-real.txt" 2>/dev/null

EXTRA="" run ListenTest Tests/ListenTest/main.swift "${ENGINE[@]}"
EXTRA="$WORK/tcpdump-real.txt" run PipelineTest Tests/PipelineTest/main.swift "${ENGINE[@]}"
EXTRA="" run WebTest Tests/WebTest/main.swift "$SRC/WebUIServer.swift" "${ENGINE[@]}"

if [ "$fail" -eq 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; exit 1; fi
