#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
if [[ "${1:-}" == --camera ]]; then
  xcrun swiftc -swift-version 5 -parse-as-library Tools/CameraReader.swift -o build/camera-reader
fi
xcrun swiftc -swift-version 5 -import-objc-header Mac/VirtualDisplay.h Shared/*.swift Camera/CameraIdentity.swift Mac/CameraSink.swift Mac/Display.swift Tools/Loopback.swift -o build/loopback
build/loopback "$@"
