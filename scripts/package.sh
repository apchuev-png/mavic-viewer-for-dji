#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP="${MAVIC_APP_OUTPUT:-/private/tmp/aero-viewer-build/Mavic Viewer for DJI.app}"
bash "$ROOT/build.sh"
mkdir -p "$ROOT/dist"
COPYFILE_DISABLE=1 ditto -c -k --keepParent "$APP" "$ROOT/dist/Mavic-Viewer-for-DJI-0.4.0-beta-arm64.zip"
cd "$ROOT/dist"
shasum -a 256 Mavic-Viewer-for-DJI-0.4.0-beta-arm64.zip > SHA256SUMS.txt
