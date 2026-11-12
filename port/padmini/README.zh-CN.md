# OPAirDrop for OPPO Pad Mini（OPD2515）— 移植说明

把 [Weverses/OPAirDrop](https://github.com/Weverses/OPAirDrop) 移植到 **OPPO Pad Mini**（OPD2515 / SM8845P "canoe" / 内核 `6.12.69-android16-6-g242e1a07f878-ab15865446-4k` / SDK 37）。

上游面向的是小米 PJZ110（SM8750）。本机是单射频、无 DBS/SBS 的高通平台，Wi-Fi 与 AWDL 的共存路径、WLAN 驱动的 vdev 类型映射、以及 mosey 的自动连接策略都需要单独处理。

- 英文技术文档（根因逐条分析）：[`README.md`](README.md)
- **后续开发文档**（编译/改脚本/改 APK/打包/调试/未完成事项）：[`DEVELOPMENT.zh-CN.md`](DEVELOPMENT.zh-CN.md)
- 发行包：[`release/OPAirDrop-KSU-v2.0.1-padmini-OPD2515.zip`](release/OPAirDrop-KSU-v2.0.1-padmini-OPD2515.zip)

---

## 一、当前状态

| 能力 | 状态 |
| --- | --- |
| iPhone 发现本机、本机发现 iPhone | 可用，最多 3 台 Apple 设备同时在线 |
| 双向文件传输 | 可用，已对 iOS 15.8.5 验证 |
| **Wi-Fi 与 AirDrop 共存** | **可用**，STA 与 AWDL 同处 5745MHz 同信道 |
| 开关 Wi-Fi 后自动恢复 | 可用，两侧都能回来，不再需要重启 |
| 传输速率 | 峰值 3.43 MB/s，均速 937 KB/s（110MB / 118s） |

### 实测快照

```
channel_state : accepting=1 vdev=3 freq=5745
target_state  : armed=1 fault=0 peers=3
                slot0 created=1 mapped=1 / slot1 created=1 mapped=1
ba_stats      : enabled=1 window=64 prepared=8 tx_ok=8 setup_failed=0
agg_stats     : aggregates=17258 msdus=74241 bytes=109775063
flow_state    : enabled=1 errors=0
wifi          : 192.168.0.100  5745MHz  866Mbps   ← 与 AWDL 同信道
mDNS 广播      : true
```

---

## 二、本版解决的六个根因

### 1. 打开 AirDrop 就断网，开关 Wi-Fi 也回不来

两道独立的墙，必须同时拆掉。

**应用侧**：mosey 在 AWDL 发现开始时调用 `WifiManager.allowAutojoinGlobal(false)`，等于把整个框架的自动连接和重连关掉。`dumpsys wifi` 里的证据：

```
API key=5 API name=AutojoinGlobal uid=10048 packageName=com.google.android.mosey toggleState=false
```

全 APK 里唯一的调用点是 `smali_classes2/byt.smali` 的 `byt.q(Z)`。顺带确认：`classes4.dex` 里那个 `DiscoveryPolicy.keepWifi()` 是**死代码**，`OPAIRSHAREDiscovery` 这个 TAG 在本机一次都没有输出过，走 UI 路径也不经过它。
→ 改法：在 `byt.q(Z)` 里插 `const/4 p1, 0x1`，强制传 `true`。

**驱动侧**：`wlan_cm_vdev_connect.c:1067`

```c
if (!wlan_dp_is_local_pkt_capture_active(psoc) &&
    policy_mgr_is_sta_mon_concurrency(psoc))
        return QDF_STATUS_E_NOSUPPORT;
```

PAS 需要的辅助 monitor vdev 正好被判定为 STA+MON 并发，于是 AWDL 一武装、所有 STA 连接都被拒。这不是硬件限制：PAS 启动时 `policy_mgr_allow_concurrency()` 本来就批准了 STA/PAS 这一对，而且紧邻的 `wlan_dp_is_local_pkt_capture_active()` 逃生口跳过的正是同一个检查。
→ 改法：条件追加 `&& !policy_mgr_opairshare_sta_coexist_enabled()`。

### 2. 速率极低（峰值 1.32 MB/s）

`wma_get_obj_mgr_peer_type()` 只映射了 STA / AP / IBSS / NDI，PAS vdev 是 `WMI_VDEV_TYPE_WIFI_PASSTHRU`(0x9)，落到 `else` 返回 0：

```
wma_create_objmgr_peer: Invalid obj peer type. Unable to create peer 0
OPAIRSHARETARGET: create vdev=3 mac=06:a4:f6:b5:a6:c0 status=16
```

后果链：没有对端对象 → ADDBA 永远建立不了（`setup_failed=265/265`）→ 没有 A-MPDU/A-MSDU → 一个 MSDU 一帧。
→ 改法：映射到 `WLAN_PEER_NDP`（与 NDI 同类型）。峰值 1.32 → 3.43 MB/s，均速 72 KB/s → 937 KB/s。

### 3. 多台 iPhone 只能同时看到一台

对端创建失败会置 `opairshare_target_fault`，`opairshare_target_reserve()` 随后拒绝学习任何新对端，只有 `DeviceMetadata` 能解析的才会升级成分享目标 —— 这就是两台 iPhone 交替出现的直接原因。随第 2 项一并修复。

### 4. AWDL 帧全部被丢弃（`errors=159156`）

`opairshare_pas_flow_queue_control()` 要求 `real_num_tx_queues == NUM_TX_QUEUES`，而 PAS 网卡 `wondertap0` 在本平台只注册了 1 个 TX 队列，于是每次调用都 `-EINVAL`，`opairshare_flow_bind_locked()` 失败。
→ 改法：去掉队列数门槛，用 `netif_tx_wake_all_queues()` 接管整个队列集合。`passthru_awdl_backpressure` 恢复为 `1`（此前只能设 0 才勉强有流量，等于放弃流控）。

### 5. 传完一次之后 `control.sh start` 直接退出（rc 9）

`transfer-idle.sh` 只在 `Active Transfers (0)` 时放行。而 mosey 会把**已结束**的传输继续挂在列表里：

```
--- Active Transfers (1) ---
TransferState(... transferJob=dyz{Completed}, isTransferFinished=true ...)
```

于是三条放行条件凑不齐，落到末尾的 `Unrecognized provider transfer state; retaining session; exit 9`，`start` 在第一步就死了，永远走不到重建。
→ 改法：删掉 `Active Transfers (0)` 这一条。顶部强证据检查已经把 `activeTransfers=[非空]` / `transferring: true` / `isTransferFinished=false` 全拦掉了，能走到末尾就说明没有未完成传输。

### 6. 只看得见 5G 热点，甚至完全连不上

`passthru_sta_coexist` 被永久留在 `3`，STA 被钉在 149，所以关掉 AirDrop 之后也只看得到 5GHz。
→ 改法：insmod 时用 `0`，仅在会话期间升到 `3`；`kernel_matches()` 接受 `0|3`。

---

## 三、补丁清单

驱动（`kernel/driver/`，均已包含在本仓库）：

| 文件 | `release/OPAirDrop-KSU-v2.0.10-padmini-OPD2515.zip` |
| --- | --- |
| `wlan_hdd_tx_rx.c` | 流控容忍单队列 PAS 网卡 |
| `wma_dev_if.c` | `WMI_VDEV_TYPE_WIFI_PASSTHRU` → `WLAN_PEER_NDP` |
| `wlan_cm_vdev_connect.c` | 共存开启时跳过 STA+MON 并发拒绝 |

驱动改动的复现脚本在 `build/`：`patch_flowq.py` / `patch_peer_type.py` / `patch_sta_mon.py`。

应用侧：

| 目标 | 改动 | 复现脚本 |
| --- | --- | --- |
| `smali_classes2/byt.smali` | `byt.q(Z)` 强制 `allowAutojoinGlobal(true)` | `build/patch_autojoin.py` |

模块脚本（`scripts/`，均为设备上正在运行的版本，改动点带 `[port-*]` 注释）：

| 脚本 | 改动 |
| --- | --- |
| `control.sh` | `[port-G]` 每次重新激活清 `receive-published-pid`，强制重发广告 |
| `coex-session.sh` | `[port-C]` 把 PAS 频点同步到 `wonder0`；`[port-H]` 并发闸门只在无 STA 时放行；`[port-I]` 同时发布 `debug.opairshare.discovery` |
| `receive-session.sh` | `[port-B]` 按 provider pid 重发准入，间隔 4 秒（1 秒会被 provider 的 15 秒重试门吞掉） |
| `transfer-idle.sh` | `[port-E]` 强/弱证据分离；已完成传输不再阻塞 `control.sh start` |
| `ui-lifecycle.sh` | `[port-E]` `close_session recover` 遇 rc 7 重试 3 次，不再直接退出 |
| `common.sh` | `[port-D/F]` `kernel_matches()` 接受 `Y|N` 与 `0|3` |

---

## 四、发行包

| 项目 | 值 |
| --- | --- |
| 文件 | `release/OPAirDrop-KSU-v2.0.4-padmini-OPD2515.zip` |
| 版本 | `v2.0.10-padmini`，`versionCode=20010`（可从 `1.0.31-port1` / 2.0.x 覆盖升级） |
| 体积 | 15,184,059 字节（14.48 MB），93 个条目 |
| SHA-256 | `192b5b469dedbe36630e05a6610b853fe9117bbf258e4764f8c37272047d264e` |

**安装要求**

- 机型 OPD2515、内核 `6.12.69-...-ab15865446-4k`、SDK 37（`customize.sh` 强校验，不匹配直接中止）
- KernelSU **且已安装元模块**（metamodule）
- 已启用 Google 服务（Mosey 依赖）
- 首次安装后**重启一次**，驱动与原生服务会自动启动

**包内与运行环境的等价性**：包内 86 个运行时文件（`bin/`、`payload/`（含 19.9MB 的补丁内核）、`system/`、`companion/`、`webroot/` 等）与设备上已验证可用的一份**逐字节一致**；只有 `module.prop`、`build-info.json`、`README.md`、`CHANGELOG.md`、`SHA256SUMS` 五个元数据文件是本次新写的。

**v2.0.1 修复的三件事**：

1. 回调 APK 的 `classes2.dex` 曾是 5.36MB 全零 —— 应用照常能跑，但所有落在 classes2 里的补丁静默失效（详见 `CHANGELOG.md`）。
2. 开机不自动连 WiFi —— mosey 关闭系统全局 autojoin，且 LSPosed 里作用于 mosey 的模块会从另一线程再次关闭。现由 `payload/native/autojoin-keep.jar` 配合 `bin/autojoin.sh` 每 30 拍重新确保，实测 12 秒内恢复。
3. 会话重建后 WiFi 不再恢复 —— `kernel_matches()` 把可调参数当成了驱动身份，导致 supervisor 静默退出。

**与上游发行包的差异**：上游清单里含本机不存在的 `payload/kernel/qca_cld3_peach_v2.ko`，直接沿用会让 `customize.sh` 以 `Payload integrity check failed` 中止。本包已按实际内容重新生成 `SHA256SUMS`（90 项全部自校验通过），并移除了上一次安装残留的 `gms-unlock/{mounts.list,SHA256SUMS}`（这两个文件会让安装脚本误判"已内置 GMS"从而禁用独立的 Unlock CN GMS 模块；`gms-unlock/` 在安装时本来就会被整目录重建）。

---

## 五、构建

内核模块：

```
port/padmini/build/step17_padmini.sh
```

对 `KSRC=/opt/p0-6.12.38/src/common` 用 `canoe_gki_wcn7750_defconfig` 构建，`autoconf.h` 追加 `CONFIG_NL80211_TESTMODE` 与 `CONFIG_DEBUG_INFO_BTF_MODULES`，`Module.symvers` 用 `dev_symvers_full.txt`（4751 行）。

校验结果：`__versions=527`，CRC 不一致 0 项，`module_layout=0x797f2b3e`，vermagic 与原厂模块一致。当前镜像补丁内核的 build-id 记录在模块的 `bin/kernel-identity.sh`（`NOTE_qca_cld3_wcn7750`），**每次重编都必须同步更新**，否则启动时的身份校验会拒绝加载。

---

## 六、已知限制

- **单射频、无 DBS/SBS**（`OPAIRSHARECOEXHW: offload=1 dbs=0 sbs=0`）。共存能成立是因为 AP 与 AWDL 恰好都在 5745（SCC）。AP 换到别的信道时 STA 必须跟随，会话会改为拆除重建，而不是共用射频。
- **固定 TX 速率仍是 VHT-MCS3**（约 52 Mbps PHY），这是当前吞吐上限。提高它要小心：广播的 AWDL 同步帧用同一个固定速率，改坏会直接毁掉发现能力。
- `opairshare_target_fault` 也会阻塞拆除。已故障的会话在重启前无法释放。
- 广播的 `_airdrop._tcp` TXT 仍较简陋（`{flags=489}`，无 `_dc`）。Apple 设备会广播 `_dc=2` 加更丰富的标志位；未观察到影响发现，但未在较新 iOS 上验证。

---

## 七、操作红线

这几条都是踩过坑之后总结的，违反其中任何一条都会得到一个"看起来像驱动坏了"的假故障。

1. **不要在会话存活时手动 `control.sh start`。**
   `activate_provider()` 第 215–216 行：supervisor 活着时直接 `return 0`（安全空操作）；只有 supervisor 已死才走重建。而重建链路 `passive_ui_baseline` 会调用 `provider.sh release`，也就是
   `pm disable-user com.google.android.mosey` + `force-stop`，**只有最后一步 `start_supervisor` 成功才会把它加回来**。中途失败就会停在"mosey 已禁用、无 supervisor"。
   恢复办法：清掉 `/data/adb/opairshare/{disabled,restoring,startup-incomplete,stack-boot,qca-swapped,mac-swapped,provider-added,server-boot,supervisor.pid}`，执行 `pm enable --user 0 com.google.android.mosey`，然后重启。

2. **不要用 `cmd wifi connect-network <SSID> wpa2 <密码>` 试探网络。**
   它会**覆盖已保存网络的密码**。输错就变成 `reason=15` / `WRONG_KEY` 的 4 次握手超时，与驱动回归的表现一模一样。要切换 Wi-Fi 请用设置界面或 `svc wifi disable/enable`（不动配置）。

3. **判断 supervisor 死活不要用 `ps | grep ui-lifecycle`。**
   它以 `/system/bin/sh ui-lifecycle.sh` 运行，进程名只有 `sh`，永远 grep 不到。应扫 `/proc/*/cmdline`，或直接读 `/data/adb/opairshare/supervisor-ready`（第二个字段是 pid）。

4. **`mosey` 被禁用时，报错是 `send returned 13`（EACCES）。**
   应用一禁用就没有 provider、没有广播、没有目标，`mosey0` 也消失，`send()` 直接被拒。看到 13 先查 `pm list packages -d | grep mosey`，不要去翻驱动计数器。

---

## 八、目录结构

| 路径 | 内容 |
| --- | --- |
| `kernel/driver/` | 与本机内核树一致的驱动源码副本（含上述三处补丁） |
| `build/` | 内核构建脚本与四个补丁复现脚本 |
| `scripts/` | 设备模块 `bin/` 的运行中快照（不是 diff，是实际运行的那份） |
| `release/` | 打包好的 KernelSU 发行包 |
| `README.md` | 英文技术文档，含逐条根因与计数器证据 |
| `README.zh-CN.md` | 本文件 |

---

## 九、致谢与许可

上游 [Weverses/OPAirDrop](https://github.com/Weverses/OPAirDrop) 由 TimelessU 开发，内置的 GMS 解锁部分改编自 fei-ke 的 Unlock CN GMS v3.8。本项目沿用原项目许可，详见 `LICENSE`、`LICENSING.md`、`THIRD_PARTY_NOTICES.md`。

本移植为个人自用性质的平台适配，未获得上游作者背书。
