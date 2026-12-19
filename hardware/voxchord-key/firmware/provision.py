"""Send only this Mac's identity and the current six-digit code over USB CDC."""
import argparse
import getpass
import json
from pathlib import Path
import re
import uuid

import serial

parser = argparse.ArgumentParser()
parser.add_argument("port", help="The new /dev/cu.usbmodem… device")
parser.add_argument("--mac-id", type=uuid.UUID)
args = parser.parse_args()
mac = args.mac_id
if mac is None:
    source = Path.home() / "Library/Application Support/iMic/paired.json"
    mac = uuid.UUID(json.loads(source.read_text())["macID"])
code = getpass.getpass("Mac pairing code / Mac 六位配对码: ").replace(" ", "")
if not re.fullmatch("[0-9]{6}", code):
    parser.error("Enter six digits / 请输入六位数字")
with serial.Serial(args.port, 115200, write_timeout=3) as port:
    port.write(f"{mac} {code}\n".encode("ascii"))
    port.flush()
print("Sent. Green confirms pairing / 已发送，绿灯确认配对完成")
