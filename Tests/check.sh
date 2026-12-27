#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tempdir=$(mktemp -d)
trap 'rm -f "$tempdir/demo-check";rmdir "$tempdir"' EXIT
xcrun swiftc OpenPod/Server.swift OpenPod/DemoLibrary.swift OpenPod/StationDirectory.swift Tests/DemoChecks.swift -o "$tempdir/demo-check"
"$tempdir/demo-check"
