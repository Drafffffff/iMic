#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WORK=$(mktemp -d /tmp/voxchord-voice-engine-tests.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -D DEBUG -swift-version 5 -O \
  -framework AppKit -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework Carbon -framework CryptoKit \
  "$ROOT/shared/Localization.swift" \
  "$ROOT/shared/LinkStatusText.swift" \
  "$ROOT/shared/iMicLink.swift" \
  "$ROOT/shared/IMicLog.swift" \
  "$ROOT/shared/DeepSeekPolicy.swift" \
  "$ROOT/shared/TextRevision.swift" \
  "$ROOT/shared/PolishOptions.swift" \
  "$ROOT/shared/Vocabulary.swift" \
  "$ROOT/mac/CloudFailure.swift" \
  "$ROOT/mac/SettingsValidation.swift" \
  "$ROOT/mac/Credentials.swift" \
  "$ROOT/mac/DeepSeek.swift" \
  "$ROOT/mac/ASR.swift" \
  "$ROOT/mac/ShortClipGate.swift" \
  "$ROOT/mac/PolishPresentation.swift" \
  "$ROOT/mac/TextHistoryStore.swift" \
  "$ROOT/mac/Brand.swift" \
  "$ROOT/mac/VoiceSessionCoordinator.swift" \
  "$ROOT/mac/LocalMicCapture.swift" \
  "$ROOT/mac/Permissions.swift" \
  "$ROOT/mac/ActivityTimers.swift" \
  "$ROOT/mac/VoiceSources.swift" \
  "$ROOT/mac/PairingStore.swift" \
  "$ROOT/mac/GlobalHotkeyMonitor.swift" \
  "$ROOT/mac/VoiceHUDPanel.swift" \
  "$ROOT/mac/InputTarget.swift" \
  "$ROOT/mac/CursorOverlay.swift" \
  "$ROOT/mac/CursorOverlayPanel.swift" \
  "$ROOT/tests/VoiceSessionEngine/OverlayGeometryTests.swift" \
  "$ROOT/tests/VoiceSessionEngine/main.swift" \
  -o "$WORK/voice-engine-tests"

"$WORK/voice-engine-tests" --resources "$ROOT/mac/Resources"
