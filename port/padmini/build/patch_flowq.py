import io
import shutil

BASE = "/opt/build-official/wlan/qcacld-3.0/core/hdd/src/wlan_hdd_tx_rx.c"
BACKUP = "/opt/p0-6.12.38/wlan_hdd_tx_rx.c.bak-flowq"

shutil.copyfile(BASE, BACKUP)

s = io.open(BASE, encoding="utf-8", errors="surrogateescape").read()

old1 = (
    "\tif (!adapter || adapter->magic != WLAN_HDD_ADAPTER_MAGIC ||\n"
    "\t    adapter->dev != dev || adapter->device_mode != QDF_PASSTHRU_MODE ||\n"
    "\t    dev->real_num_tx_queues != NUM_TX_QUEUES)\n"
    "\t\treturn -EINVAL;"
)
new1 = (
    "\tif (!adapter || adapter->magic != WLAN_HDD_ADAPTER_MAGIC ||\n"
    "\t    adapter->dev != dev || adapter->device_mode != QDF_PASSTHRU_MODE)\n"
    "\t\treturn -EINVAL;\n"
    "\t/* OPAirShare canoe: the PAS netdev is registered with a single TX queue,\n"
    "\t * so requiring real_num_tx_queues == NUM_TX_QUEUES rejected every call and\n"
    "\t * silently disabled completion-backed flow control: the bridge bind then\n"
    "\t * failed and every AWDL frame was dropped. Accept the reduced set.\n"
    "\t */\n"
)

assert s.count(old1) == 1, "old1 count=%d" % s.count(old1)
s = s.replace(old1, new1)

old2 = (
    "\tadapter->pause_map &= ~OPAIRSHARE_PAS_PAUSE_BIT;\n"
    "\tglobal = adapter->pause_map;\n"
    "\tsub = adapter->subqueue_pause_map;\n"
    "\tif (!global) {"
)
new2 = (
    "\tadapter->pause_map &= ~OPAIRSHARE_PAS_PAUSE_BIT;\n"
    "\tglobal = adapter->pause_map;\n"
    "\tsub = adapter->subqueue_pause_map;\n"
    "\tif (dev->real_num_tx_queues < NUM_TX_QUEUES) {\n"
    "\t\t/* Single-queue PAS netdev: the per-AC subqueue arithmetic below\n"
    "\t\t * would address queues that do not exist. Own the whole set.\n"
    "\t\t */\n"
    "\t\tif (!global && !sub) {\n"
    "\t\t\tnetif_tx_wake_all_queues(dev);\n"
    "\t\t\twoke = dev->real_num_tx_queues;\n"
    "\t\t}\n"
    "\t\tgoto out;\n"
    "\t}\n"
    "\tif (!global) {"
)

assert s.count(old2) == 1, "old2 count=%d" % s.count(old2)
s = s.replace(old2, new2)

io.open(BASE, "w", encoding="utf-8", errors="surrogateescape", newline="\n").write(s)
print("patched: " + BASE)
