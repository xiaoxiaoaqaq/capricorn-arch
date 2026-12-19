#!/usr/bin/env python3
"""Minimal Android sparse image helper (read/convert), no root needed."""
import argparse
import os
import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC3
CHUNK_CRC32 = 0xCAC4


class SparseImage:
    def __init__(self, path):
        self.path = path
        self.f = open(path, "rb")
        hdr = self.f.read(28)
        (magic, self.major, self.minor, self.file_hdr_sz,
         self.chunk_hdr_sz, self.blk_sz, self.total_blks,
         self.total_chunks, self.checksum) = struct.unpack("<IHHHHIIII", hdr)
        if magic != SPARSE_MAGIC:
            raise ValueError("not an Android sparse image")
        self.logical_size = self.total_blks * self.blk_sz
        self.f.seek(self.file_hdr_sz)
        self.chunks = []
        pos = self.file_hdr_sz
        for _ in range(self.total_chunks):
            self.f.seek(pos)
            ch = self.f.read(12)
            if len(ch) != 12:
                raise ValueError("truncated chunk header")
            ctype, _res, chunk_sz, total_sz = struct.unpack("<HHII", ch)
            data_off = pos + self.chunk_hdr_sz
            self.chunks.append((ctype, chunk_sz, total_sz, data_off))
            pos = data_off + total_sz - self.chunk_hdr_sz

    def iter_ranges(self):
        logical = 0
        for ctype, chunk_sz, total_sz, data_off in self.chunks:
            nbytes = chunk_sz * self.blk_sz
            if nbytes == 0:
                continue
            yield ctype, logical, nbytes, data_off, total_sz
            logical += nbytes

    def extract_range(self, out, offset, length):
        """Write logical [offset, offset+length) to out at relative position 0."""
        cur = offset
        end = offset + length
        self.f.seek(self.file_hdr_sz)
        for ctype, logical, nbytes, data_off, total_sz in self.iter_ranges():
            seg_start = logical
            seg_end = logical + nbytes
            if seg_end <= cur:
                continue
            if seg_start >= end:
                break
            if ctype == CHUNK_DONT_CARE:
                cur = max(cur, min(seg_end, end))
                continue
            if ctype == CHUNK_FILL:
                self.f.seek(data_off)
                fill = self.f.read(4)
                a = max(seg_start, cur)
                b = min(seg_end, end)
                n = b - a
                if fill == b"\x00\x00\x00\x00":
                    out.seek(a - offset)
                    out.seek(a - offset + n)
                else:
                    out.seek(a - offset)
                    out.write((fill * (n // 4 + 1))[:n])
                cur = b
                continue
            if ctype == CHUNK_RAW:
                a = max(seg_start, cur)
                b = min(seg_end, end)
                self.f.seek(data_off + (a - seg_start))
                left = b - a
                pos = a
                while left > 0:
                    buf = self.f.read(min(left, 1 << 20))
                    if not buf:
                        raise ValueError("truncated raw chunk")
                    out.seek(pos - offset)
                    out.write(buf)
                    pos += len(buf)
                    left -= len(buf)
                cur = b
                continue
        return out


def to_raw(sparse_path, raw_path):
    img = SparseImage(sparse_path)
    total = img.logical_size
    with open(raw_path, "wb") as out:
        out.truncate(total)
        done = 0
        for ctype, logical, nbytes, data_off, total_sz in img.iter_ranges():
            if ctype == CHUNK_DONT_CARE:
                pass
            elif ctype == CHUNK_FILL:
                img.f.seek(data_off)
                fill = img.f.read(4)
                if fill != b"\x00\x00\x00\x00":
                    out.seek(logical)
                    chunk = fill * (nbytes // 4)
                    out.write(chunk)
            elif ctype == CHUNK_RAW:
                out.seek(logical)
                left = nbytes
                img.f.seek(data_off)
                while left > 0:
                    buf = img.f.read(min(left, 1 << 20))
                    if not buf:
                        raise ValueError("truncated raw chunk")
                    out.write(buf)
                    left -= len(buf)
            done += nbytes
        out.truncate(total)
        print(f"{raw_path}: {total} bytes logical, {os.path.getsize(raw_path)} bytes apparent")
    return img


def cmd_info(args):
    img = SparseImage(args.image)
    print(f"image={args.image}")
    print(f"block_size={img.blk_sz} total_blocks={img.total_blks} "
          f"logical={img.logical_size} ({img.logical_size/2**30:.2f} GiB)")
    print(f"chunks={img.total_chunks}")
    for i, (ctype, chunk_sz, total_sz, data_off) in enumerate(img.chunks[:10]):
        print(f"  chunk[{i}] type=0x{ctype:x} blocks={chunk_sz} bytes={chunk_sz*img.blk_sz} "
              f"data_off={data_off} total_sz={total_sz}")


def cmd_raw(args):
    to_raw(args.image, args.output)


def cmd_extract(args):
    img = SparseImage(args.image)
    with open(args.output, "wb") as out:
        out.truncate(args.length)
        img.extract_range(out, args.offset, args.length)
    print(f"extracted {args.length} bytes at {args.offset} -> {args.output}")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("info")
    p.add_argument("image")
    p.set_defaults(func=cmd_info)
    p = sub.add_parser("raw")
    p.add_argument("image")
    p.add_argument("output")
    p.set_defaults(func=cmd_raw)
    p = sub.add_parser("extract")
    p.add_argument("image")
    p.add_argument("offset", type=int)
    p.add_argument("length", type=int)
    p.add_argument("output")
    p.set_defaults(func=cmd_extract)
    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
