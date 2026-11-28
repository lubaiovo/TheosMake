"""Create resources and append a verified ZIP to a native Windows installer.

Only Python's standard library is used. The appended SHA detects corruption;
publisher authentication requires Authenticode signing the final executable.
"""
import argparse
import hashlib
import json
import shutil
import struct
import zlib
from pathlib import Path


def make_icon(path):
    size = 256
    rows = []
    for y in range(size):
        row = bytearray()
        for x in range(size):
            r, g, b = 23, 28, 52
            # A terminal chevron and underscore, deliberately legible at 16px.
            if (58 <= x <= 134 and abs(abs(y - 122) - (x - 58) * .70) < 12) or (
                140 <= x <= 203 and 162 <= y <= 181
            ):
                r, g, b = 119, 156, 255
            row.extend((r, g, b, 255))
        rows.append(b"\0" + row)
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b"")
    path.write_bytes(struct.pack("<HHH", 0, 1, 1) + struct.pack("<BBBBHHII", 0, 0, 0, 0, 1, 32, len(png), 22) + png)


def pack(stub, payload, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    with stub.open("rb") as src, payload.open("rb") as archive, output.open("wb") as dst:
        shutil.copyfileobj(src, dst)
        offset = dst.tell()
        while block := archive.read(1024 * 1024):
            digest.update(block)
            dst.write(block)
        size = dst.tell() - offset
        dst.write(b"THEOSMAKEPKG0001" + struct.pack("<QQ", offset, size) + digest.digest())
    h = hashlib.sha256()
    with output.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    info = {"file": str(output.resolve()), "bytes": output.stat().st_size,
            "stubBytes": offset, "payloadBytes": size, "payloadSHA256": digest.hexdigest(),
            "sha256": h.hexdigest(), "signed": False}
    output.with_suffix(".exe.json").write_text(json.dumps(info, indent=2), encoding="utf-8")
    output.with_suffix(".exe.sha256").write_text(h.hexdigest() + "  " + output.name + "\n", encoding="utf-8")
    print(json.dumps(info, indent=2))


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--icon", type=Path)
    p.add_argument("--stub", type=Path)
    p.add_argument("--payload", type=Path)
    p.add_argument("--output", type=Path)
    a = p.parse_args()
    if a.icon:
        make_icon(a.icon)
    else:
        if not all((a.stub, a.payload, a.output)):
            p.error("--stub, --payload and --output are required")
        if a.output.resolve() in (a.stub.resolve(), a.payload.resolve()):
            p.error("output must be separate from its inputs")
        pack(a.stub, a.payload, a.output)
