#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tempdir=$(mktemp -d)
trap 'rm -f "$tempdir/demo-check" "$tempdir/car-check" "$tempdir/radio-check";rmdir "$tempdir"' EXIT
xcrun swiftc OpenPod/Server.swift OpenPod/DemoLibrary.swift OpenPod/StationDirectory.swift OpenPod/Routes.swift Tests/DemoChecks.swift -o "$tempdir/demo-check"
"$tempdir/demo-check"
xcrun swiftc OpenPod/Server.swift OpenPod/DemoLibrary.swift OpenPod/StationDirectory.swift OpenPod/Routes.swift OpenPod/CarLogic.swift Tests/CarChecks.swift -o "$tempdir/car-check"
"$tempdir/car-check"
xcrun swiftc OpenPod/RadioCollection.swift Tests/RadioCollectionChecks.swift -o "$tempdir/radio-check"
"$tempdir/radio-check"
