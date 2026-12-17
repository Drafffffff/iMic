#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WORK=$(mktemp -d /tmp/imic-ble-reconnect.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
BINARY="$WORK/ble-${WORK##*.}"
cat "$ROOT/ios/iMic/LinkClient.swift" "$ROOT/tests/BLEReconnect/ClientHarness.swift" > "$WORK/LinkClient.swift"
xcrun swiftc -D DEBUG -swift-version 5 -O \
  "$ROOT/shared/Localization.swift" "$ROOT/shared/LinkStatusText.swift" "$ROOT/shared/MacSelection.swift" \
  "$ROOT/shared/BLEReconnectPolicy.swift" "$ROOT/shared/iMicLink.swift" "$ROOT/shared/PolishOptions.swift" \
  "$ROOT/shared/IMicLog.swift" "$ROOT/mac/PairingStore.swift" "$ROOT/mac/LinkServer.swift" \
  "$ROOT/mac/BLEBridge.swift" "$WORK/LinkClient.swift" "$ROOT/ios/iMic/BLELinkClient.swift" \
  "$ROOT/tests/BLEReconnect/main.swift" \
  -framework Network -framework CryptoKit -framework CoreBluetooth -framework Combine -framework Security \
  -o "$BINARY"
"$BINARY"
