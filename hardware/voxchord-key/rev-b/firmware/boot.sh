#!/bin/bash
# Build in a disposable, recursive checkout of Adafruit nRF52 Bootloader 0.9.2.
set -eu
cd "$(dirname "$0")"
boot=${1:?Pass the bootloader checkout}
dest="$boot/src/boards/voxkey"
mkdir -p "$dest"
cp boot/board.{mk,h} "$dest/"
file=_build/build-voxkey/voxkey_bootloader-0.9.2_s140_7.3.0.hex
cp "$boot/src/boards/feather_nrf52840_express/pinconfig.c" "$dest/"
make -C "$boot" BOARD=voxkey CC="arm-none-eabi-gcc -Wno-error=array-bounds" GIT_VERSION=0.9.2 -B -j 6 "$file"
cp "$boot/$file" artifacts/loader-s140.hex
