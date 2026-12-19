"""Check this board's flash layout and build a one-shot SWD image. Requires intelhex."""
import binascii
import hashlib
from pathlib import Path
import struct
from intelhex import IntelHex

out = Path(__file__).resolve().parent / "artifacts"
application = IntelHex(str(out / "application.hex"))
loader = IntelHex(str(out / "loader-s140.hex"))
start, nvs, boot, settings = 0x27000, 0xEC000, 0xF4000, 0xFF000

def word(image, address):
    return struct.unpack("<I", image.gets(address, 4))[0]

# S140 size stored at MBR_SIZE + SOFTDEVICE_INFO_STRUCT_OFFSET + 8.
assert word(loader, 0x3008) == application.minaddr() == start
assert word(loader, 0x10001014) == boot and word(loader, 0x10001018) == 0xFE000
assert application.maxaddr() < nvs and 0x20000000 < word(application, start) <= 0x20040000
assert start < word(application, start+4) <= application.maxaddr()
assert all(end <= start or first >= boot for first, end in loader.segments())
application_bytes = set(application.addresses())
uf2 = (out / "application.uf2").read_bytes()
assert len(uf2) % 512 == 0
for number, offset in enumerate(range(0, len(uf2), 512)):
    block = uf2[offset:offset+512]
    m1,m2,flags,addr,size,seq,count,family = struct.unpack_from("<8I", block)
    assert (m1,m2,block[-4:]) == (0x0A324655,0x9E5D5157,b'0o\xb1\x0a')
    assert flags & 0x2000 and family == 0xADA52840
    assert number == seq and count*512 == len(uf2) and size == 256
    assert addr == start+number*size and addr+size <= nvs
    for i,byte in enumerate(block[32:32+size]):
        if addr+i in application_bytes:assert byte == application[addr+i]
assert addr <= application.maxaddr() < addr+size
# Adafruit 0.9.2 sdk11 bootloader_types.h: bank_0, CRC16, bank_1, padding,
# active length and four empty fields for SD/loader updates. SWD assumes a new,
# erased part. A later UF2 install writes its own metadata.
data = application.tobinstr()
crc = binascii.crc_hqx(data, 0xFFFF)
assert crc
loader.start_addr = application.start_addr = None
loader.merge(application, overlap='error')
loader.puts(settings,struct.pack('<HHHxx5I',1,crc,0xff,len(data),0,0,0,0))
loader.write_hex_file(str(out / 'factory.hex'))
readback=IntelHex(str(out / 'factory.hex'))
assert readback.gets(start,8)==application.gets(start,8)
assert word(readback,settings+8)==len(data)
assert binascii.crc_hqx(readback.tobinstr(start=start,size=len(data)),0xFFFF)==word(readback,settings)>>16
assert all(end<=nvs or first>=boot for first,end in readback.segments())
with (out/'SHA256SUMS').open('w') as f:
    for name in ['application.hex','application.uf2','loader-s140.hex','factory.hex']:
        print(hashlib.sha256((out/name).read_bytes()).hexdigest(),name,sep='  ',file=f)
print(f'{count} UF2 blocks, HEX payload {len(data)} B, CRC16 {crc:04X}. S140 / app / NVS / loader layout passed.')
