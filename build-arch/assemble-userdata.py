#!/usr/bin/env python3
"""Assemble a child-GPT userdata image for xiaomi-capricorn.

Layout (4096-byte sectors):
  LBA 0            protective MBR
  LBA 1..33        primary GPT
  LBA 2048         pmOS_boot  (480 MiB, ext4, filesystem UUID preserved)
  LBA 124928       pmOS_root  (8 GiB now, grown to 54.27 GiB on first boot)
  end              backup GPT

The root ext4 is created at 8 GiB and its partition is also 8 GiB, so the
initial image only contains 8 GiB of real data.  The free space up to the
backup GPT is emitted as sparse DONT_CARE blocks: the phone's flash writes
only the useful regions, and postmarketOS initramfs grows the partition to
100% and runs resize2fs on first boot.
"""
import argparse
import os
import struct
import subprocess
import sys
import uuid
import zlib

SECTOR = 4096
BOOT_START = 2048
BOOT_SECTORS = 122880
ROOT_START = 124928
ROOT_SECTORS = 8 * 1024**3 // SECTOR  # 2097152 sectors = 8 GiB
MAX_ZERO_BLOCKS = 16384              # 64 MiB; avoids bootloader 32-bit overflow
DISK_BYTES = 0xDAF7DF000
ROOT_UUID = "8eff3199-53fb-4625-93b4-4db4a54b893f"
BOOT_UUID = "a427c803-5e72-40b8-8915-f956d0c0220a"


def make_gpt(path, total_sectors):
    root_sectors = ROOT_SECTORS
    script = f"""label: gpt
unit: sectors
sector-size: 4096

start={BOOT_START}, size={BOOT_SECTORS}, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="pmOS_boot"
start={ROOT_START}, size={root_sectors}, type=B921B045-1DF0-41C3-AF44-4C6F280D3FAE, name="pmOS_root"
"""
    subprocess.run(
        ["sfdisk", "--force", "--no-tell-kernel", "--sector-size", "4096", path],
        input=script.encode(),
        check=True,
    )
    return root_sectors


def copy_sparse(src_path, dst, dst_offset):
    """Copy src file into dst at offset, skipping holes and zero blocks."""
    with open(src_path, "rb") as src:
        size = os.path.getsize(src_path)
        pos = 0
        while pos < size:
            # find next data extent
            try:
                data_start = src.seek(pos, os.SEEK_DATA)
            except OSError:
                break
            if data_start >= size:
                break
            try:
                data_end = src.seek(data_start, os.SEEK_HOLE)
            except OSError:
                data_end = size
            src.seek(data_start)
            chunk_off = data_start
            while chunk_off < data_end:
                n = min(1 << 20, data_end - chunk_off)
                buf = src.read(n)
                if len(buf) < n:
                    buf += b"\0" * (n - len(buf))
                if any(buf):
                    dst.seek(dst_offset + chunk_off)
                    dst.write(buf)
                chunk_off += n
            pos = data_end


def raw_to_sparse(src_path, dst_path, blk=4096, dontcare_from=None):
    """Write an Android sparse image.

    Zero blocks before ``dontcare_from`` become FILL (must really be zero on
    disk); zero blocks at/after it become DONT_CARE (flash tool skips them,
    leaving whatever was there before).  Non-zero data is emitted as RAW
    chunks of at most 1 MiB.
    """
    size = os.path.getsize(src_path)
    assert size % blk == 0
    with open(src_path, "rb") as src, open(dst_path, "wb") as out:
        out.write(b"\0" * 28)  # placeholder header
        total_blks = size // blk
        chunks = 0
        pend_type = None
        pend_blocks = 0

        def flush_pending():
            nonlocal chunks, pend_type, pend_blocks
            if not pend_blocks:
                return
            if pend_type == 0xCAC2:
                out.write(struct.pack("<HHII", 0xCAC2, 0, pend_blocks, 16))
                out.write(b"\0" * 4)
            else:
                out.write(struct.pack("<HHII", 0xCAC3, 0, pend_blocks, 12))
            chunks += 1
            pend_type = None
            pend_blocks = 0

        def add_zeros(off, nbytes):
            nonlocal pend_type, pend_blocks
            end = off + nbytes
            if dontcare_from is None or end <= dontcare_from:
                ranges = ((0xCAC2, off, end),)
            elif off >= dontcare_from:
                ranges = ((0xCAC3, off, end),)
            else:
                ranges = ((0xCAC2, off, dontcare_from),
                          (0xCAC3, dontcare_from, end))
            for kind, a, b in ranges:
                if b <= a:
                    continue
                total = (b - a) // blk
                while total:
                    if pend_type is not None and pend_type != kind:
                        flush_pending()
                    if pend_type is None:
                        pend_type = kind
                    take = min(total, MAX_ZERO_BLOCKS - pend_blocks)
                    pend_blocks += take
                    total -= take
                    if pend_blocks >= MAX_ZERO_BLOCKS:
                        flush_pending()

        def write_raw(run):
            nonlocal chunks
            flush_pending()
            out.write(struct.pack("<HHII", 0xCAC1, 0, len(run) // blk,
                                  12 + len(run)))
            out.write(run)
            chunks += 1

        pos = 0
        while pos < size:
            try:
                ds = src.seek(pos, os.SEEK_DATA)
            except OSError:
                ds = size
            if ds > pos:
                add_zeros(pos, ds - pos)
            if ds >= size:
                break
            try:
                de = src.seek(ds, os.SEEK_HOLE)
            except OSError:
                de = size
            src.seek(ds)
            read_pos = ds
            run = bytearray()
            while read_pos < de:
                n = min(blk, de - read_pos)
                buf = src.read(n)
                if len(buf) < n:
                    buf += b"\0" * (n - len(buf))
                if any(buf):
                    run += buf
                    if len(run) >= (1 << 20):
                        write_raw(run)
                        run = bytearray()
                else:
                    if run:
                        write_raw(run)
                        run = bytearray()
                    add_zeros(read_pos, n)
                read_pos += n
            if run:
                write_raw(run)
            pos = de
        if pos < size:
            add_zeros(pos, size - pos)
        flush_pending()
        end = out.tell()
        out.seek(0)
        hdr = struct.pack("<IHHHHIIII", 0xED26FF3A, 1, 0, 28, 12, blk,
                          total_blks, chunks, 0)
        out.write(hdr)
        out.seek(end)
    print(f"sparse: {dst_path} logical={size} chunks={chunks} "
          f"file={os.path.getsize(dst_path)}")


def verify(path):
    with open(path, "rb") as f:
        # protective MBR
        f.seek(0)
        mbr = f.read(512)
        assert mbr[510:512] == b"\x55\xaa", "missing MBR signature"
        # GPT header
        f.seek(SECTOR)
        hdr = f.read(92)
        assert hdr[:8] == b"EFI PART", "missing GPT header"
        hsize = struct.unpack_from("<I", hdr, 12)[0]
        crc = struct.unpack_from("<I", hdr, 16)[0]
        tmp = bytearray(hdr[:hsize])
        tmp[16:20] = b"\0" * 4
        assert zlib.crc32(tmp) & 0xFFFFFFFF == crc, "GPT header CRC mismatch"
        entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
        num = struct.unpack_from("<I", hdr, 80)[0]
        esz = struct.unpack_from("<I", hdr, 84)[0]
        ecrc = struct.unpack_from("<I", hdr, 88)[0]
        f.seek(entries_lba * SECTOR)
        entries = f.read(num * esz)
        assert zlib.crc32(entries) & 0xFFFFFFFF == ecrc, "GPT entries CRC mismatch"
        print("GPT partitions:")
        for i in range(num):
            e = entries[i * esz:(i + 1) * esz]
            if not any(e[:16]):
                continue
            first, last, attrs = struct.unpack_from("<QQQ", e, 32)
            name = e[56:128].decode("utf-16-le").split("\0")[0]
            print(f"  p{i+1}: start={first} end={last} sectors={last-first+1} "
                  f"({(last-first+1)*SECTOR/2**30:.2f} GiB) name={name}")
            # filesystem UUID for the ones we care about
            f.seek(first * SECTOR + 1024)
            sb = f.read(0x78)
            if sb[0x38:0x3a] == b"\x53\xef":
                print(f"      ext4 UUID={uuid.UUID(bytes=sb[0x68:0x78])} "
                      f"blocks={struct.unpack_from('<I', sb, 4)[0]}")
        f.seek((struct.unpack_from('<Q', hdr, 24)[0]) * SECTOR)
        bkp = f.read(8)
        print("backup GPT:", "OK" if bkp == b"EFI PART" else f"MISSING ({bkp!r})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bootpart", required=True)
    ap.add_argument("--rootfs", required=True)
    ap.add_argument("--raw", required=True)
    ap.add_argument("--sparse", required=True)
    ap.add_argument("--verify-only", action="store_true")
    args = ap.parse_args()

    total_sectors = DISK_BYTES // SECTOR
    print(f"disk: {DISK_BYTES} bytes, {total_sectors} sectors of {SECTOR}")
    if not args.verify_only:
        with open(args.raw, "wb") as out:
            out.truncate(DISK_BYTES)
        root_sectors = make_gpt(args.raw, total_sectors)
        print(f"root partition sectors: {root_sectors}")
        with open(args.raw, "r+b") as dst:
            print("copying boot partition...")
            copy_sparse(args.bootpart, dst, BOOT_START * SECTOR)
            print("copying root filesystem...")
            copy_sparse(args.rootfs, dst, ROOT_START * SECTOR)
            dst.flush()
            os.fsync(dst.fileno())
        verify(args.raw)
        print("converting to Android sparse...")
        dontcare_from = (ROOT_START + ROOT_SECTORS) * SECTOR
        print(f"dont-care from byte offset {dontcare_from}")
        raw_to_sparse(args.raw, args.sparse, dontcare_from=dontcare_from)
    verify(args.raw)


if __name__ == "__main__":
    main()
