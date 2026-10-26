# OPAirDrop on OPPO Pad Mini (OPD2515 / SM8845P "canoe" / kernel 6.12.69)

> 中文移植说明与发行包：**[`README.zh-CN.md`](README.zh-CN.md)** ·
> 后续开发文档：**[`DEVELOPMENT.zh-CN.md`](DEVELOPMENT.zh-CN.md)** ·
> **[`release/OPAirDrop-KSU-v2.0.0-padmini-OPD2515.zip`](release/OPAirDrop-KSU-v2.0.0-padmini-OPD2515.zip)**

Private working copy of [Weverses/OPAirDrop](https://github.com/Weverses/OPAirDrop) with the changes needed
to make it work on the OPPO Pad Mini. Base commit: `28a3a1d`.

Status: **working**. Bidirectional AirDrop transfer verified against an iPhone on iOS 15.8.5, and up to three
Apple devices are visible on the pad simultaneously. **Wi-Fi and AirDrop now coexist**: the pad keeps its STA
association (same channel, 5745 MHz) while the PAS vdev is armed, and both sides recover from a Wi-Fi toggle.

## What is in here

| Path | Content |
| --- | --- |
| `kernel/driver/wlan_hdd_tx_rx.c` | **patched** — flow control tolerates the single-queue PAS netdev |
| `kernel/driver/wma_dev_if.c` | **patched** — `WMI_VDEV_TYPE_WIFI_PASSTHRU` added to the objmgr peer-type mapping |
| `kernel/driver/wlan_cm_vdev_connect.c` | **patched** — STA connect is no longer rejected by the STA+MON concurrency gate |
| `apk/byt.smali` | **patched** — `WifiManager.allowAutojoinGlobal()` is forced to `true` |
| `port/padmini/scripts/` | as-running snapshot of the eight shell scripts from the device module |
| `port/padmini/build/step17_padmini.sh` | build recipe used for `qca_cld3_wcn7750.ko` |
| `port/padmini/build/patch_flowq.py` | reproduces the `wlan_hdd_tx_rx.c` change on a build tree |
| `port/padmini/build/patch_peer_type.py` | reproduces the `wma_dev_if.c` change on a build tree |
| `port/padmini/build/patch_sta_mon.py` | reproduces the `wlan_cm_vdev_connect.c` change on a build tree |
| `port/padmini/build/patch_autojoin.py` | reproduces the `byt.smali` change on a decoded APK tree |

`port/padmini/scripts/` is a snapshot, not a diff: the released module on the device carries a newer
generation of those scripts than this repository's `module/bin/`, so the two diverge for reasons
unrelated to the port. The snapshot is what actually runs.

## Root causes found and fixed

### 1. AWDL target peer creation always failed (this was the throughput killer)

`wma_get_obj_mgr_peer_type()` in `kernel/driver/wma_dev_if.c` mapped only STA / AP / IBSS / NDI vdevs.
The PAS vdev is registered as `WMI_VDEV_TYPE_WIFI_PASSTHRU` (0x9), which fell through to the `else`
branch and returned 0:

```
wma_create_objmgr_peer: Invalid obj peer type. Unable to create peer 0
OPAIRSHARETARGET: create vdev=3 mac=06:a4:f6:b5:a6:c0 status=16
```

Consequences: no peer object → ADDBA could never be established
(`opairshare_ba_stats: setup_failed=265/265`) → no A-MPDU / A-MSDU → one MSDU per frame.
Measured peak throughput was 1.32 MB/s.

Fix: map `WMI_VDEV_TYPE_WIFI_PASSTHRU` to `WLAN_PEER_NDP`, the same objmgr type NDI uses.

The failure also set `opairshare_target_fault`, which made `opairshare_target_reserve()` refuse to learn
any further peer. Because only peers whose `DeviceMetadata` resolves are promoted to a share target, that
quarantine is what made **one iPhone visible at a time**, alternating between devices.

### 2. Completion-backed flow control was silently disabled

`opairshare_pas_flow_queue_control()` required `dev->real_num_tx_queues == NUM_TX_QUEUES`. The PAS netdev
(`wondertap0`) is registered with a single TX queue on this platform, so every call returned `-EINVAL`,
`opairshare_flow_bind_locked()` failed and **every AWDL frame was dropped** (`opairshare_awdl_flow_state:
errors=159156`). The only way to get traffic flowing was `passthru_awdl_backpressure=0`, which gives up
flow control entirely.

Fix: drop the queue-count requirement and own the whole queue set via `netif_tx_wake_all_queues()` when
`real_num_tx_queues < NUM_TX_QUEUES`. `passthru_awdl_backpressure` is back to `1`.

### 3. Wi-Fi was taken over by mosey, then locked out by the driver

Two independent walls had to come down; fixing either one alone is not enough.

**Wall A — the app side.** `dumpsys wifi` showed

```
API key=5 API name=AutojoinGlobal uid=10048 packageName=com.google.android.mosey toggleState=false
```

mosey calls `WifiManager.allowAutojoinGlobal(false)` when AWDL discovery starts. The only caller in the
APK is `byt.q(Z)` (`smali_classes2/byt.smali`), so the whole framework autojoin — including reconnect
after a Wi-Fi toggle — was switched off for as long as a session lived. `classes4.dex` does contain a
`DiscoveryPolicy.keepWifi()` helper, but it is dead code on this build: the `OPAIRSHAREDiscovery` tag
never logs a single line, on the UI path either.

Fix: force the argument to `true` in `byt.q(Z)` (`port/padmini/build/patch_autojoin.py`).

**Wall B — the driver side.** With autojoin back on, connects were still rejected:

```
wlan_cm_vdev_connect.c:1067  if (!wlan_dp_is_local_pkt_capture_active(psoc) &&
                                  policy_mgr_is_sta_mon_concurrency(psoc))
                                  return QDF_STATUS_E_NOSUPPORT;
```

The auxiliary monitor vdev that PAS needs registers as STA + MON concurrency, so `cm_connect_start_ind()`
refused every connect while AWDL was armed. This is not a hardware limit: the driver already approves the
STA/PAS pair inside `policy_mgr_allow_concurrency()` when the PAS session starts, and the
local-packet-capture escape hatch skips the exact same check. So the fix reuses that predicate for
OPAirShare instead of inventing a new one (`port/padmini/build/patch_sta_mon.py`).

**Why the upstream release is not the answer.** `payload/app-callback/base.apk` in the upstream v1.0.31 zip
is byte-identical to the APK on the device (`sha256 54dd7fb3…`), and its `build-info.json` describes the
base as `"captured deployed PJZ110 auto-coexistence stack"`. The APK layer is therefore not the difference;
PJZ110 coexists because of its own firmware/`policy_mgr`, not because of anything in the APK.

**Result.** After both patches, the pad holds `PAS accepting=1 freq=5745` and a live STA association at the
same time, on the *same* channel 5745 (SCC, no DBS — this chip reports `dbs=0 sbs=0`):

```
accepting=1 vdev=3 freq=5745      <- AWDL armed
inet 192.168.0.100  STA 5745MHz 866 Mbps   <- Wi-Fi, same channel
mDNS advertising: true   targets: renyun的iPhone, 毛清根的iPhone
ping 223.6.6.6  -> ONLINE
```

Toggling Wi-Fi off/on is now survivable on both sides — previously this needed a reboot:

```
BEFORE   adv=1 targets=2 wifi=192.168.0.100 | accepting=1 freq=5745
OFF      adv=0 targets=  wifi=none          | accepting=0 freq=0
ON       adv=1 targets=2 wifi=192.168.0.100 | accepting=1 freq=5745
+60s     adv=1 targets=2 wifi=192.168.0.100 | accepting=1 freq=5745
```

Driver counters in the coexisting state, with two iPhones attached:

```
opairshare_awdl_target_state: armed=1 fault=0 vdev=2 peers=2
  slot0 46:54:4f:64:dd:34 created=1 mapped=1
  slot1 06:a4:f6:b5:a6:c0 created=1 mapped=1
opairshare_ba_stats:    prepared=8 tx_ok=8 setup_failed=0
opairshare_agg_stats:   aggregates=4787 msdus=20470 bytes=30248418
opairshare_awdl_flow_state: enabled=1 errors=0
```

Operational note: never probe the STA side with a guessed passphrase.
`cmd wifi connect-network <ssid> wpa2 <pass>` **overwrites the saved password** of an existing network, so
a wrong guess turns into a permanent `reason=15` / `WRONG_KEY` 4-way-handshake timeout that looks exactly
like a driver regression. Use the Settings UI, or `svc wifi disable/enable` (which does not touch configs).

## Measured result

Same class of transfer, before and after both fixes:

| | before | after |
| --- | --- | --- |
| peak TX | 1,380,741 B/s (1.32 MB/s) | 3,598,977 B/s (3.43 MB/s) |
| average TX | 72,560 B/s | 937,172 B/s |
| 110 MB took | 817 s (59 MB) | 118 s |

Driver counters after the fix:

```
opairshare_awdl_flow_state: enabled=1 held=1 errors=0
opairshare_awdl_target_state: armed=1 fault=0 peers=3
  slot0 82:c5:be:97:44:35 created=1 mapped=1
  slot1 06:a4:f6:b5:a6:c0 created=1 mapped=1
  slot2 06:3a:8c:fd:2c:6d created=1 mapped=1
opairshare_ba_stats:   requests=4 prepared=4 tx_ok=4 setup_failed=0
opairshare_agg_stats:  aggregates=17344 msdus=73548 bytes=108882742
```

## Module script changes

These live in `port/padmini/scripts/` and all carry a `[port-*]` comment at the edit site.

- `coex-wifi.sh` — `passthru_sta_armed()`: while a PAS vdev is armed and healthy, a missing STA association
  is not treated as "no service". This platform drops the STA as soon as the PAS vdev starts on 5745
  (the disconnect is `src 5 = CM_OSIF_DISCONNECT`, i.e. north-bound), and without this the supervisor tore
  the session down and re-prepared forever in a 5–7 s loop.
- `coex-session.sh` — `tick` mirrors the PAS frequency onto `wonder0`. `wonder0` is mac80211's own phy and
  keeps whatever channel it was created on; it sat on 2437 MHz while the radio was on 5745, so every frame
  handed to mac80211 was counted by `wonder0` but never reached the air.
- `receive-session.sh` — the admission gate is edge-triggered by mosey, so the module republishes it per
  provider start (4 s gap; a 1 s gap is swallowed by the provider's 15 s retry gate).
- `transfer-idle.sh` — split "strong" (real in-flight transfer) from "weak" (`busy=1`,
  `isTransferFinished=false`) evidence, with a 60 s release for weak-only state. A completed entry parked in
  `Active Transfers (1)` used to block teardown forever.
- `ui-lifecycle.sh` — retries `close_session recover` up to three times on rc 7 instead of exiting and
  leaving the radio owned by a dead session.
- `common.sh` — `kernel_matches()` accepts `Y`/`N` for `passthru_awdl_backpressure` and `0`/`3` for
  `passthru_sta_coexist`, since both are tunables and not part of the module identity.
- `coex-session.sh` — two more edges:
  - `[port-H]` `passthru_awdl_allow_concurrent` is only `Y` when there is no STA to protect
    (`class` is `disconnected`/`disabled`). With a STA present the gate has to run, otherwise
    `policy_mgr` never registers the STA/PAS pair. Without a STA the gate would refuse PAS outright and
    AirDrop would not start at all in the no-Wi-Fi case.
  - `[port-I]` the injected `DiscoveryPolicy` reads `debug.opairshare.discovery` only, while the module
    historically set `debug.op13.discovery`; both are now published.
- `control.sh` — `[port-G]` clears `receive-published-pid` on every (re)activation so advertising is
  republished once per activation. mosey keeps its provider pid when Wi-Fi is toggled but drops
  advertising, and the pid-keyed bounce in `receive-session.sh` would then never fire again.

## Build

`port/padmini/build/step17_padmini.sh` builds `qca_cld3_wcn7750.ko` against
`KSRC=/opt/p0-6.12.38/src/common` with `canoe_gki_wcn7750_defconfig`, `CONFIG_NL80211_TESTMODE` and
`CONFIG_DEBUG_INFO_BTF_MODULES` appended to `autoconf.h`, and `dev_symvers_full.txt` as `Module.symvers`
(4751 lines). The resulting module loads as the stock module name, so the vendor HAL comes up normally.

Verified: `__versions=527`, zero CRC mismatches, `module_layout=0x797f2b3e`, vermagic identical to the
stock module.

## Known limitations

- ~~**Wi-Fi and AirDrop are mutually exclusive on this platform.**~~ **Resolved** — see
  "3. Wi-Fi was taken over by mosey, then locked out by the driver". The STA now stays associated on the
  PAS channel. Note that `passthru_ndi_no_up` must stay `1`: enabling it also sends `WMI_VDEV_UP` to the
  aux monitor vdev, which the firmware rejects (`OPAIRSHAREAUXSTOPFAIL: phase=sync status=-22`) and the
  session churns.
- **`passthru_sta_coexist` must be `0` at insmod** and only raised to `3` for the duration of a session.
  Leaving it at `3` pins the STA to 149 permanently, so only 5 GHz APs are visible even with AirDrop off.
- **Single radio, no DBS/SBS** (`OPAIRSHARECOEXHW: offload=1 dbs=0 sbs=0`). Coexistence only works because
  both the PAS vdev and the AP ended up on 5745. If the AP is on a different channel the STA has to follow
  it, and the AWDL session is torn down and re-prepared instead of sharing the radio.
- Fixed TX rate is still VHT-MCS3 (`Fixed Tx rate preamble:2 bw:2 gi:2 nss:2 mcs:3`, ~52 Mbps PHY), which
  is the remaining throughput ceiling. Raising it needs care: the same fixed rate is used for the
  broadcast AWDL sync frames, so a bad value breaks discovery.
- `opairshare_target_fault` also blocks teardown. A faulted session cannot be released without a reboot.
- Advertised `_airdrop._tcp` TXT is minimal (`{flags=489}`, no `_dc`). Apple devices advertise
  `_dc=2` plus a richer flag set; not observed to block discovery, but unverified against recent iOS.
