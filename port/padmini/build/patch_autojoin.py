"""Patch mosey's global-autojoin helper so Wi-Fi is never handed over.

byt.q(Z) is the only caller of WifiManager.allowAutojoinGlobal in this build
(smali_classes2/byt.smali). mosey invokes it with false when AWDL discovery
starts, which both disables auto-reconnect and shows up in `dumpsys wifi` as

    API key=5 API name=AutojoinGlobal uid=10048 toggleState=false

That is why the STA never came back after the takeover. Forcing the argument to
true keeps the framework free to reconnect while a Passthru session is active.

Unlike the driver patches this one operates on a decoded APK tree, so the target
path is a required argument:

    apktool d -f -o /tmp/mosey base.apk
    python3 port/padmini/build/patch_autojoin.py /tmp/mosey
    apktool b /tmp/mosey -o mosey-patched.apk
    # then splice only classes2.dex back into the original APK and re-sign
"""
import io
import os
import sys

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

PATH = os.path.join(sys.argv[1], "smali_classes2/byt.smali")
if not os.path.exists(PATH):
    print("missing", PATH)
    sys.exit(1)

s = io.open(PATH, encoding="utf-8", errors="surrogateescape").read()

MARKER = "# opairshare: never disable global autojoin"
if MARKER in s:
    print("already patched", PATH)
    sys.exit(0)

old = (
    ".method private final q(Z)Ljava/lang/Object;\n"
    "    .locals 0\n"
    "\n"
    "    .line 1\n"
    "    :try_start_0\n"
    "    iget-object p0, p0, Lbyt;->j:Landroid/net/wifi/WifiManager;\n"
    "\n"
    "    .line 2\n"
    "    .line 3\n"
    "    invoke-virtual {p0, p1}, Landroid/net/wifi/WifiManager;->allowAutojoinGlobal(Z)V\n"
)

new = (
    ".method private final q(Z)Ljava/lang/Object;\n"
    "    .locals 0\n"
    "\n"
    "    .line 1\n"
    "    :try_start_0\n"
    "    iget-object p0, p0, Lbyt;->j:Landroid/net/wifi/WifiManager;\n"
    "\n"
    "    # opairshare: never disable global autojoin; Wi-Fi must be able to\n"
    "    # reconnect while the AWDL session owns the channel.\n"
    "    const/4 p1, 0x1\n"
    "\n"
    "    .line 2\n"
    "    .line 3\n"
    "    invoke-virtual {p0, p1}, Landroid/net/wifi/WifiManager;->allowAutojoinGlobal(Z)V\n"
)

n = s.count(old)
if n != 1:
    print("anchor count=%d" % n)
    sys.exit(1)

io.open(PATH, "w", encoding="utf-8", errors="surrogateescape", newline="\n").write(s.replace(old, new))
print("patched", PATH)
