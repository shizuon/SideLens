#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
if [[ "${1:-}" == --camera ]]; then
  xcrun swiftc -swift-version 5 Tools/CameraReader.swift Shared/Link.swift Shared/LANTransport.swift Shared/VideoFlow.swift Mac/CameraSink.swift -o build/camera-reader
fi
xcrun swiftc -swift-version 5 -import-objc-header Mac/VirtualDisplay.h Shared/*.swift Mac/CameraSink.swift Mac/Display.swift Tools/Loopback.swift -o build/loopback
build/loopback "$@"
