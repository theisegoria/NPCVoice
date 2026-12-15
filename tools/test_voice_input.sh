#!/bin/bash
# This CPU-only test has no dependency on MLX, speech assets, or audio devices.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 6 -parse-as-library -module-name NPCListen -emit-module \
    -emit-module-path "$out/NPCListen.swiftmodule" -emit-library -static \
    Sources/NPCListen/*.swift -o "$out/libNPCListen.a"
swiftc -swift-version 6 -parse-as-library -I "$out" -L "$out" -lNPCListen \
    App/Sources/VoiceInputSession.swift Tests/VoiceInputChecks/VoiceInputChecks.swift -o "$out/check"
"$out/check"
