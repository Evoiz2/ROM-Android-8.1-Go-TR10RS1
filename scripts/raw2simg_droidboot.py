#!/usr/bin/env python3
"""
Convert a raw ext4 image into Android Sparse v1.0 format strictly compatible
with Intel droidboot (4096-byte blocks, ONLY RAW 0xCAC1 and DONTCARE 0xCAC3
chunks — NEVER FILL 0xCAC2 chunks).
"""
import argparse
import os
import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
CHUNK_TYPE_RAW = 0xCAC1
CHUNK_TYPE_FILL = 0xCAC2
CHUNK_TYPE_DONTCARE = 0xCAC3
BLK_SZ = 4096
FILE_HDR_FMT = "<IHHHHIIII"  # 28 bytes
CHUNK_HDR_FMT = "<HHII"      # 12 bytes
MAX_RAW_CHUNK_BLOCKS = 16384 # 64 MiB per RAW chunk


def convert_raw_to_sparse(src_path: str, dst_path: str) -> None:
    size = os.path.getsize(src_path)
    if size % BLK_SZ != 0:
        raise ValueError(f"Image size {size} is not a multiple of {BLK_SZ}")
    total_blks = size // BLK_SZ
    zero_blk = b"\x00" * BLK_SZ

    chunks = []  # list of (chunk_type, blk_count, start_blk)
    cur_type = None
    cur_start = 0
    cur_count = 0

    with open(src_path, "rb") as f:
        for blk_idx in range(total_blks):
            blk = f.read(BLK_SZ)
            btype = CHUNK_TYPE_DONTCARE if blk == zero_blk else CHUNK_TYPE_RAW
            if cur_type == btype and (btype != CHUNK_TYPE_RAW or cur_count < MAX_RAW_CHUNK_BLOCKS):
                cur_count += 1
            else:
                if cur_type is not None:
                    chunks.append((cur_type, cur_count, cur_start))
                cur_type = btype
                cur_start = blk_idx
                cur_count = 1
        if cur_type is not None:
            chunks.append((cur_type, cur_count, cur_start))

    file_hdr = struct.pack(
        FILE_HDR_FMT,
        SPARSE_MAGIC,
        1, 0,           # v1.0
        28,             # file_hdr_sz
        12,             # chunk_hdr_sz
        BLK_SZ,
        total_blks,
        len(chunks),
        0,              # image_checksum
    )

    with open(src_path, "rb") as fin, open(dst_path, "wb") as fout:
        fout.write(file_hdr)
        for ctype, cblks, cstart in chunks:
            data_sz = cblks * BLK_SZ if ctype == CHUNK_TYPE_RAW else 0
            fout.write(struct.pack(CHUNK_HDR_FMT, ctype, 0, cblks, 12 + data_sz))
            if ctype == CHUNK_TYPE_RAW:
                fin.seek(cstart * BLK_SZ)
                remaining = data_sz
                while remaining > 0:
                    buf = fin.read(min(remaining, 4 * 1024 * 1024))
                    if not buf:
                        raise EOFError("Unexpected EOF reading raw image")
                    fout.write(buf)
                    remaining -= len(buf)

    print(f"Sparse v1.0 written: {dst_path} ({total_blks} blocks, {len(chunks)} chunks, 0 FILL chunks)")


def verify_sparse(path: str) -> None:
    with open(path, "rb") as f:
        hdr = f.read(28)
        magic, maj, minv, fhs, chs, bsz, tblks, nchunks, _ = struct.unpack(FILE_HDR_FMT, hdr)
        assert magic == SPARSE_MAGIC, f"Bad magic: {hex(magic)}"
        assert (maj, minv) == (1, 0), f"Unexpected version {maj}.{minv}"
        assert bsz == BLK_SZ, f"Unexpected blk_sz {bsz}"
        seen_blks = 0
        for i in range(nchunks):
            ch = f.read(12)
            ctype, _, cblks, totalsz = struct.unpack(CHUNK_HDR_FMT, ch)
            if ctype == CHUNK_TYPE_FILL:
                raise AssertionError(f"Chunk {i} is FILL (0xCAC2), incompatible with droidboot!")
            if ctype not in (CHUNK_TYPE_RAW, CHUNK_TYPE_DONTCARE):
                raise AssertionError(f"Unsupported chunk type {hex(ctype)} at {i}")
            f.seek(totalsz - 12, os.SEEK_CUR)
            seen_blks += cblks
        assert seen_blks == tblks, f"Block mismatch: {seen_blks} != {tblks}"
    print(f"Verified droidboot-safe Sparse v1.0: {path} ({tblks} blocks, {nchunks} chunks)")


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("src")
    p.add_argument("dst", nargs="?")
    p.add_argument("--verify", action="store_true")
    args = p.parse_args()
    if args.verify:
        verify_sparse(args.src)
    else:
        if not args.dst:
            sys.exit("dst path required")
        convert_raw_to_sparse(args.src, args.dst)
        verify_sparse(args.dst)


if __name__ == "__main__":
    main()
