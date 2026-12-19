"""Opt-in macOS test: host build of firmware link.c -> product headless Mac -> real ASR.
Requires a configured Model Studio key (DASHSCOPE_API_KEY or BAILIAN_API_KEY).
All audio is system-synthesized. The Mac app runs with --no-input and a private store.
"""
import argparse
import os
from pathlib import Path
import re
import socket
import subprocess as sp
import tempfile
import time
import wave

ap=argparse.ArgumentParser()
ap.add_argument("client",type=Path)
ap.add_argument("mac_binary",type=Path)
ap.add_argument("--use-app-config",action="store_true",help="Let the Mac app read its usual credential sources")
args=ap.parse_args()
with tempfile.TemporaryDirectory(prefix="vk-asr-") as tmp:
    root=Path(tmp)
    if args.use_app_config:
        for relative in [".zshenv",".zprofile",".zshrc",".bash_profile",".bashrc",".profile",
                         ".config/fish/config.fish","Library/Application Support/iMic/credentials.json"]:
            source=Path.home()/relative
            if source.is_file():
                dst=root/relative;dst.parent.mkdir(parents=True,exist_ok=True)
                dst.symlink_to(source)
    with socket.socket() as pick:
        pick.bind(("127.0.0.1",0));port=pick.getsockname()[1]
    voices=sp.check_output(["say","-v","?"],text=True)
    voice=re.search(r"^(.+?)\s+zh_CN\b",voices,re.M)
    phrase="把今天讨论的交互细节整理成一页说明。" if voice else "Turn the discussion into a one page summary."
    sp.run(["say",*(["-v",voice[1].strip()] if voice else []),"-o",root/"speech.aiff",phrase],check=True)
    sp.run(["afconvert","-f","WAVE","-d","LEI16" + "@16000","-c","1",root/"speech.aiff",root/"speech.wav"],check=True)
    with wave.open(str(root/"speech.wav")) as w:
        (root/"speech.pcm").write_bytes(w.readframes(w.getnframes()))
    with (root/"server.log").open("w") as log:
        proc=sp.Popen([args.mac_binary.resolve(),"--headless","--no-input",f"--port={port}"],
                      stdout=log,stderr=sp.STDOUT,env={**os.environ,"CFFIXED_USER_HOME":tmp})
        try:
            for _ in range(100):
                s=(root/"server.log").read_text()
                mid=re.search(r"^MAC_ID=([A-Fa-f0-9-]+)$",s,re.M)
                code=re.search(r"^PAIR_CODE=([0-9]{6})$",s,re.M)
                if mid and code and "LISTENING" in s:break
                if proc.poll() is not None:raise RuntimeError("Mac fixture exited before listening")
                time.sleep(.1)
            else:raise RuntimeError("Mac fixture did not start")
            sp.run([args.client.resolve(),str(port),mid[1],code[1],root/"test-token",root/"speech.pcm"],check=True)
            s=(root/"server.log").read_text()
            result=re.search(r"^ASR_RAW (.+)$",s,re.M)
            if not result or "pasted=false" not in s:raise RuntimeError("Missing transcript or unexpected input")
            print("PASS firmware client -> production Mac -> cloud ASR (loopback, no typing)")
            print(result[1])
        finally:
            proc.terminate();proc.wait(timeout=10)
