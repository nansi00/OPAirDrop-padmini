"""Splice a rebuilt classes2.dex into an original mosey APK.

Keeps every other entry byte-identical to SRC, which is what the upstream
mosey/discovery/build.py does: only classes2.dex carries the patch, everything
else (assets, resources, the injected classes4.dex, MANIFEST.MF) must stay as
shipped.

Guards against the failure that produced a 5.36 MB all-zero classes2.dex: the
incoming dex must be a real dex file and must keep the same class count as the
one it replaces. apktool silently reuses decoded_clean/build/, and a corrupted
cache there yields a zero-filled dex that still has the right file length.

Usage:
    python splice_dex2.py <src.apk> <rebuilt.apk> <out.apk>
"""
import hashlib
import struct
import sys
import zipfile

if len(sys.argv) != 4:
    print(__doc__)
    sys.exit(2)

SRC, REBUILT, OUT = sys.argv[1], sys.argv[2], sys.argv[3]


def dex_info(data, label):
    if data[:4] != b"dex\n":
        raise SystemExit("%s: not a dex file (magic=%r)" % (label, data[:8]))
    class_defs = struct.unpack_from("<I", data, 0x60)[0]
    file_size = struct.unpack_from("<I", data, 0x20)[0]
    if file_size != len(data):
        raise SystemExit("%s: header file_size=%d but length=%d" % (label, file_size, len(data)))
    return class_defs


with zipfile.ZipFile(SRC) as src:
    original = src.read("classes2.dex")
    orig_classes = dex_info(original, "original classes2.dex")
    orig_entries = {i.filename: src.read(i.filename) for i in src.infolist()}

with zipfile.ZipFile(REBUILT) as rb:
    new_dex = rb.read("classes2.dex")
new_classes = dex_info(new_dex, "rebuilt classes2.dex")

if new_classes != orig_classes:
    raise SystemExit(
        "class count mismatch: original=%d rebuilt=%d -- the rebuild is incomplete"
        % (orig_classes, new_classes)
    )

with zipfile.ZipFile(SRC) as src, zipfile.ZipFile(OUT, "w") as dst:
    for info in src.infolist():
        data = new_dex if info.filename == "classes2.dex" else src.read(info.filename)
        dst.writestr(info, data)

with zipfile.ZipFile(SRC) as a, zipfile.ZipFile(OUT) as b:
    assert set(a.namelist()) == set(b.namelist()), "entry set changed"
    changed = []
    for name in a.namelist():
        if a.read(name) != b.read(name):
            changed.append(name)
    assert changed == ["classes2.dex"], "unexpected entries changed: %s" % changed

print("original classes2.dex class_defs =", orig_classes)
print("spliced  classes2.dex class_defs =", new_classes)
print("changed entries =", ["classes2.dex"])
print("sha256 =", hashlib.sha256(open(OUT, "rb").read()).hexdigest())
