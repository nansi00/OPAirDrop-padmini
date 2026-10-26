"""Let the STA associate while the OPAirShare PAS session owns the channel.

cm_connect_start_ind() refuses any connect while policy_mgr reports STA + MON
concurrency, which is exactly what the auxiliary monitor vdev looks like:

    if (!wlan_dp_is_local_pkt_capture_active(psoc) &&
        policy_mgr_is_sta_mon_concurrency(psoc))
            return QDF_STATUS_E_NOSUPPORT;

The driver already approves the STA/PAS pair at PAS start
(policy_mgr_allow_concurrency succeeds), and the packet-capture escape hatch
shows this rejection is not a hardware limit. Reuse it for OPAirShare so the STA
may stay associated on 5745 next to the monitor and the Passthru vdev.

Run from the repository root:

    python3 port/padmini/build/patch_sta_mon.py
"""
import io
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
CONNECT = os.path.join(ROOT, "kernel/driver/wlan_cm_vdev_connect.c")
API = os.path.join(ROOT, "kernel/driver/wlan_policy_mgr_api.h")

# 1) export the existing predicate so CM can consult it.
s = io.open(API, encoding="utf-8", errors="surrogateescape").read()
if "bool policy_mgr_opairshare_sta_coexist_enabled(void);" not in s:
    anchor = "bool policy_mgr_is_sta_mon_concurrency(struct wlan_objmgr_psoc *psoc);"
    n = s.count(anchor)
    if n != 1:
        print("api anchor count=%d" % n)
        sys.exit(1)
    s = s.replace(
        anchor,
        anchor
        + "\n\n/* OPAirShare: true when the fixed-149 STA/PAS coexistence path is armed. */\n"
        + "bool policy_mgr_opairshare_sta_coexist_enabled(void);",
    )
    io.open(API, "w", encoding="utf-8", errors="surrogateescape", newline="\n").write(s)
    print("patched", API)
else:
    print("already patched", API)

# 2) skip the STA+MON rejection when OPAirShare coexistence is enabled.
s = io.open(CONNECT, encoding="utf-8", errors="surrogateescape").read()
if "!policy_mgr_opairshare_sta_coexist_enabled()" in s:
    print("already patched", CONNECT)
    sys.exit(0)

old = (
    "\tif (!wlan_dp_is_local_pkt_capture_active(psoc) &&\n"
    "\t    policy_mgr_is_sta_mon_concurrency(psoc))\n"
    "\t\treturn QDF_STATUS_E_NOSUPPORT;"
)
new = (
    "\t/*\n"
    "\t * OPAirShare (padmini): the auxiliary monitor vdev that the Passthru\n"
    "\t * session needs shows up here as STA + MON concurrency, so every STA\n"
    "\t * connect was rejected while AWDL was armed and the pad lost Wi-Fi.\n"
    "\t * The STA/PAS pair is already approved at PAS start by\n"
    "\t * policy_mgr_allow_concurrency(), and the local-packet-capture escape\n"
    "\t * hatch above proves this is not a hardware limit.\n"
    "\t */\n"
    "\tif (!wlan_dp_is_local_pkt_capture_active(psoc) &&\n"
    "\t    policy_mgr_is_sta_mon_concurrency(psoc) &&\n"
    "\t    !policy_mgr_opairshare_sta_coexist_enabled())\n"
    "\t\treturn QDF_STATUS_E_NOSUPPORT;"
)
n = s.count(old)
if n != 1:
    print("connect anchor count=%d" % n)
    sys.exit(1)
io.open(CONNECT, "w", encoding="utf-8", errors="surrogateescape", newline="\n").write(s.replace(old, new))
print("patched", CONNECT)
