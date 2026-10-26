import io
import shutil

BASE = "/opt/build-official/wlan/qcacld-3.0/core/wma/src/wma_dev_if.c"
BACKUP = "/opt/p0-6.12.38/wma_dev_if.c.bak-passthru"

shutil.copyfile(BASE, BACKUP)

s = io.open(BASE, encoding="utf-8", errors="surrogateescape").read()

old = (
    "\t} else if (wma->interfaces[vdev_id].type == WMI_VDEV_TYPE_NDI) {\n"
    "\t\tobj_peer_type = WLAN_PEER_NDP;\n"
    "\t} else {\n"
    "\t\twma_err(\"Couldn't find peertype for type %d and sub type %d\",\n"
)

new = (
    "\t} else if (wma->interfaces[vdev_id].type == WMI_VDEV_TYPE_NDI) {\n"
    "\t\tobj_peer_type = WLAN_PEER_NDP;\n"
    "\t} else if (wma->interfaces[vdev_id].type ==\n"
    "\t\t   WMI_VDEV_TYPE_WIFI_PASSTHRU) {\n"
    "\t\t/* OPAirShare canoe: the PAS vdev uses the passthru type (0x9),\n"
    "\t\t * which this mapping never handled. Every AWDL target peer create\n"
    "\t\t * therefore returned \"Invalid obj peer type\", so neither the peer\n"
    "\t\t * nor the ADDBA session was ever armed and A-MSDU stayed off.\n"
    "\t\t */\n"
    "\t\tobj_peer_type = WLAN_PEER_NDP;\n"
    "\t} else {\n"
    "\t\twma_err(\"Couldn't find peertype for type %d and sub type %d\",\n"
)

assert s.count(old) == 1, "anchor count=%d" % s.count(old)
s = s.replace(old, new)

io.open(BASE, "w", encoding="utf-8", errors="surrogateescape", newline="\n").write(s)
print("patched: " + BASE)
