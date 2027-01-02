#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
"$ROOT/scripts/fetch-sparkle.sh"
WORK=$(mktemp -d /tmp/imic-pairing-popup.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
python3 - "$ROOT" "$WORK" <<'PY'
import pathlib,re,sys
root=pathlib.Path(sys.argv[1]);work=pathlib.Path(sys.argv[2])
source=(root/'mac/main.swift').read_text().split('// MARK: - Entry point')[0]
(work/'AppDelegate.swift').write_text(source)
paths=re.findall(r'"\$ROOT/([^"\n]+\.swift)"', (root/'scripts/build-mac.sh').read_text())
paths=[str(root/p) if p!='mac/main.swift' else str(work/'AppDelegate.swift') for p in paths if not p.startswith('tools/')]
(work/'sources.txt').write_text('\n'.join(paths)+'\n')
PY
SOURCES=()
while IFS= read -r source; do SOURCES+=("$source"); done < "$WORK/sources.txt"
xcrun swiftc -D DEBUG -swift-version 5 -framework AppKit -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework IOKit -framework Speech -framework Network -framework CryptoKit \
  -F "$ROOT/build/vendor/Sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/build/vendor/Sparkle" \
  -framework ApplicationServices -framework Vision -framework ScreenCaptureKit -framework ServiceManagement \
  "${SOURCES[@]}" "$ROOT/tests/DockPresence/RegisteredPolicy.swift" "$ROOT/tests/PairingPopup/main.swift" -o "$WORK/pairing-popup-tests"
for language in en zh-Hans; do
  "$WORK/pairing-popup-tests" --ui-preview=settings-external-key -AppleLanguages "($language)" "$@"
done
