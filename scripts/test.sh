#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
node --test Telemetry/model.test.mjs Telemetry/pilot.test.mjs Telemetry/localization.test.mjs
swiftc -module-cache-path /private/tmp/mavic-swift-cache Sources/Localization.swift Tests/main.swift -o /private/tmp/aero-localization-test
/private/tmp/aero-localization-test
swiftc -module-cache-path /private/tmp/mavic-swift-cache Tests/AVPlayerSmoke.swift -o /private/tmp/aero-avplayer-test
AERO_AVPLAYER_TEST=/private/tmp/aero-avplayer-test node Tests/video-integration.mjs
