"""Export Link v1 constants from the repository's sole protocol source."""
from pathlib import Path
import re
import sys
s = (Path(__file__).resolve().parents[3] / "shared/iMicLink.swift").read_text()
def one(pattern):
    result = re.findall(pattern, s)
    if len(result) != 1:
        raise ValueError(f"Review Link protocol change: {pattern}")
    return result[0]
names = ["Service", "Uplink", "Downlink", "Identity"]
lines = ["/* Generated from shared/iMicLink.swift. */", "#pragma once"]
for name in names:
    uuid = one(r'ble' + name + r'UUID = "([0-9A-F-]+)"')
    components = ", ".join("0x" + part for part in uuid.split("-"))
    lines.append(f"#define VK_{name.upper()} BT_UUID_INIT_128(BT_UUID_128_ENCODE({components}))")
for kind, salt in [("PAIR", "salt"), ("SESSION", "token")]:
    info = one(r'salt: ' + salt + r', info: "([^"]+)"')
    lines.append(f'#define VK_{kind}_INFO "{info}"')
adpcm_shift = one(r'audioADPCMFeature\s*=\s*1\s*<<\s*(\d+)')
lines.append(f"#define VK_AUDIO_ADPCM_FEATURE (1 << {adpcm_shift})")
ble_prefix = one(r'bleNamePrefix\s*=\s*"([^"]+)"')
lines.append(f'#define VK_BLE_NAME_PREFIX "{ble_prefix}"')
lines.append('#define VK_HW_REV "rev-b"')
lines.append('#define VK_FW_VERSION "0.3.0"')
Path(sys.argv[1]).write_text("\n".join(lines) + "\n")
