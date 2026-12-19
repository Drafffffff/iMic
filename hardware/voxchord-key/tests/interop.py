"""Run on macOS with a Zephyr v4.1.0 west workspace and its pinned mbedtls."""
from pathlib import Path
import argparse
import os
import subprocess as sp
import tempfile

ap=argparse.ArgumentParser()
ap.add_argument("zephyr",type=Path,help="Zephyr source directory")
ap.add_argument("--mbed-build",type=Path,help="Reuse native Mbed TLS CMake build")
ap.add_argument("--export-host-client",type=Path,help="Copy the host fixture binary for a separate headless ASR test")
args=ap.parse_args()
tests=Path(__file__).resolve().parent
repo=tests.parents[2]
z=args.zephyr.resolve()
mbed=z.parent/"modules/crypto/mbedtls"
env=os.environ.copy()
env.setdefault("DEVELOPER_DIR","/Applications/Xcode.app/Contents/Developer")
def run(*cmd):
    sp.run(list(map(str,cmd)),check=True,env=env)
with tempfile.TemporaryDirectory(prefix="vk-interop-") as tmp:
    work=Path(tmp)
    includes=work/"include"
    for name in ["types.h","toolchain.h","kernel.h","sys/util.h","sys/__assert.h","sys/printk.h","sys/byteorder.h",
                 "settings/settings.h","random/random.h","drivers/hwinfo.h"]:
        stub=includes/"zephyr"/name
        stub.parent.mkdir(parents=True,exist_ok=True)
        stub.write_text('#include "host.h"\n')
    run("python3",tests.parent/"firmware/protocol_header.py",work/"link_constants.h")
    build=args.mbed_build or work/"mbed"
    if not args.mbed_build:
        run("cmake","-S",mbed,"-B",build,"-DENABLE_TESTING=OFF","-DENABLE_PROGRAMS=OFF")
        run("cmake","--build",build,"--target","mbedcrypto","-j","6")
    run("clang","-std=gnu11","-Wno-pointer-sign","-I",tests,"-I",includes,"-I",work,
        "-I",tests.parent/"firmware/src","-I",z/"include","-I",mbed/"include",
        tests.parent/"firmware/src/link.c",z/"lib/utils/json.c",z/"lib/utils/base64.c",
        tests/"client.c",build/"library/libmbedcrypto.a","-o",work/"client")
    run("xcrun","swiftc","-swift-version","5","-O",*(repo/p for p in [
        "shared/Localization.swift","shared/PolishOptions.swift","shared/IMicLog.swift","shared/iMicLink.swift",
        "mac/PairingStore.swift","mac/LinkServer.swift"]),tests/"main.swift","-framework","Network",
        "-framework","CryptoKit","-o",work/"test")
    run(work/"test",work/"client",work/"store")
    if args.export_host_client:
        import shutil
        shutil.copy2(work/"client",args.export_host_client)
