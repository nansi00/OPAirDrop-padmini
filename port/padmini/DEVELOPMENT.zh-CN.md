# 后续开发文档（OPPO Pad Mini 移植）

面向"下一次要改东西的人"。三份文档分工：

| 文档 | 回答什么问题 |
| --- | --- |
| `README.zh-CN.md` | 这一版是什么、修了哪六个根因、实测数据 |
| `README.md` | 英文技术分析，逐条根因与计数器证据原文 |
| **本文件** | **接下来怎么改、怎么编译、怎么验证、哪里还没做完** |

---

## 一、环境与源码地图

内核编译在 **WSL** 里跑，设备侧操作走 `adb`（需 root）。

| 路径 | 内容 |
| --- | --- |
| `/opt/p0-6.12.38/src/common` | `KSRC`，本机内核源码树 |
| `/opt/build-official/wlan` | qcacld-3.0 + qca-wifi-host-cmn 驱动树（改驱动就在这） |
| `/opt/p69/clang19-bin` | 交叉编译器（clang 19） |
| `/opt/p69/qca-shim` | 由构建脚本重建的 include shim，不要手改 |
| `_rel1031/dev_symvers_full.txt` | 设备真实 `Module.symvers`（4751 行），CRC 校验基准 |
| `_rel1031/build_repl_padmini/` | 内核模块产物 |
| `_dev/` | 打补丁与打包的辅助脚本 |
| `p0/opairdrop-src/` | 本仓库（`port/padmini/` 下是移植内容） |

设备侧：

| 路径 | 内容 |
| --- | --- |
| `/data/adb/modules/opairshare/` | 模块目录（`bin/`、`payload/`、`system/`） |
| `/data/adb/opairshare/` | 运行时状态（标志位、日志、会话快照），**不在模块目录内** |
| `/sys/module/qca_cld3_wcn7750/parameters/` | 驱动计数器与可调参数 |

三份脚本副本，改动时必须同步：

1. 设备：`/data/adb/modules/opairshare/bin/`（真正运行的）
2. 本地镜像：`_dev/binx/bin/`
3. 仓库快照：`port/padmini/scripts/`（随发行包一起发布，必须等于设备上的那份）

---

## 二、改什么 → 走哪条流程

| 要改的东西 | 流程 | 是否必须重启 |
| --- | --- | --- |
| C 驱动（qcacld / wma / hdd） | **A** 重编内核模块 | 是 |
| 模块 shell 脚本 | **B** 改脚本文本 | 否（重跑 `control.sh start`） |
| mosey 行为（自动连接、广告策略） | **C** 改回调 APK | 是 |
| 只改版本号/文档/清单 | **D** 打发行包 | 否 |

一条硬规则：**动过任何一个就重新走 D**，否则 `SHA256SUMS` 与包内容会不一致，安装时 `customize.sh` 会以 `Payload integrity check failed` 中止。

---

## 三、流程 A：改驱动并重编

```bash
# WSL 内
bash /mnt/c/Users/Mao/Documents/padmini-airdrop/_rel1031/step17_padmini.sh
```

脚本做的事：核对基线身份 → 往 `autoconf.h` 补 `CONFIG_NL80211_TESTMODE` 与
`CONFIG_DEBUG_INFO_BTF_MODULES` → 重建 `qca-shim` 指向本树 → 用
`canoe_gki_wcn7750_defconfig` 编译 → `aarch64-linux-gnu-strip --strip-debug` →
用 `dev_symvers_full.txt` 逐项比对 `__versions`。

**通过标准**（四条全中才算成功）：

```
__versions=527   CRC不一致=0   设备表无=0
module_layout=0x797f2b3e
vermagic 与原厂模块完全一致
strip 后 size ≈ 19,967,800
```

### 必做但最容易漏的一步：回写 build-id

模块启动时会用 `bin/kernel-identity.sh` 里的 `NOTE_*` 校验内核身份，不匹配直接拒绝加载。

```bash
# 取新 build-id
aarch64-linux-gnu-readelf -n qca_cld3_wcn7750.ko | grep -A1 'Build ID'
# 或
readelf -n qca_cld3_wcn7750.ko | sed -n 's/.*Build ID: //p'
```

把结果写进 `bin/kernel-identity.sh` 的 `NOTE_qca_cld3_wcn7750=`。当前值：

```
NOTE_qca_cld3_wcn7750      = 040000001400000003000000474e55003473bb88a917df664c031132444c4f967f2579fe
STOCK_NOTE_qca_cld3_wcn7750= 040000001400000003000000474e5500e85d2dda5e2cd599a1899721eed057691d9e3b4a   ← 原厂，勿动
```

`STOCK_NOTE_*` 是原厂模块的指纹，用于"还原"与"准入"判断，**不要跟着改**。

部署：

```bash
adb push qca_cld3_wcn7750.ko /data/local/tmp/
adb shell 'su -c "cp -f /data/local/tmp/qca_cld3_wcn7750.ko /data/adb/modules/opairshare/payload/kernel/ && md5sum /data/adb/modules/opairshare/payload/kernel/qca_cld3_wcn7750.ko"'
```

然后重启，等 PAS armed（约 115 秒）。

---

## 四、流程 B：改模块脚本

1. 设备上先备份：`cp -f bin/x.sh bin/x.sh.bak-portX`
2. 改设备上的文件 → 立刻 `sh bin/x.sh` 或对应子命令自测
3. 同步两处：`_dev/binx/bin/` 和 `port/padmini/scripts/`
4. 在改动点写 `[port-X]` 注释说明原因（仓库里靠这个注释追溯）

注意 `set -eu`：这些脚本普遍开了严格模式，任何未定义变量或非零返回都会让整个脚本静默退出。表现是"命令返回 0 但什么都没做"，排查时加 `sh -x`。

**不要**在会话存活时跑 `control.sh start`，语义见 `README.zh-CN.md` 第七节第 1 条。

---

## 五、流程 C：改回调 APK

回调 APK 是"原 APK 只替换 `classes2.dex`"的产物，其余条目（含原签名块与已注入的 `classes4.dex`）逐字节保持不变。

```bash
# 1. 解码原回调 APK
apktool d -f -o /tmp/mosey p0/opairdrop-src/port/padmini/release/...  # 或设备上的 payload/app-callback/base.apk

# 2. 打补丁（脚本自带幂等检查，已打过会直接返回）
python port/padmini/build/patch_autojoin.py /tmp/mosey

# 3. 重打包
apktool b /tmp/mosey -o rebuilt.apk

# 4. 只拼接 classes2.dex（_dev/splice_dex2.py 里有断言：条目集合必须完全相同）
python _dev/splice_dex2.py

# 5. 签名后推到设备
adb push base-autojoin-patched.apk /data/local/tmp/
adb shell 'su -c "cp -f /data/local/tmp/base-autojoin-patched.apk /data/adb/modules/opairshare/payload/app-callback/base.apk"'
```

**必须同步 `APP-CALLBACK-SHA256SUMS`**：`bin/app-check.sh` 与 `bin/callback.sh` 会用
`base_digest` 校验它，不一致会导致回调挂载被判定失败。改完执行：

```bash
adb shell 'su -c "cd /data/adb/modules/opairshare && sha256sum payload/app-callback/base.apk"'
```

把新值写进 `APP-CALLBACK-SHA256SUMS` 里 `base.apk` 那一行。当前值
`2c76245ca8774a52b8b73987a3bd12709f0dcb7457df1b9b0066134f079a7072`。

踩过的坑：`apktool.yml` 里 `minSdkVersion: 36` 会导致 `dexVersion must be within [0, 999]`，改成 `31` 即可。

---

## 六、流程 D：打发行包

```bash
cd _rel1031/rel
python regen_sums.py pkg_stage        # 重算 SHA256SUMS
python make_zip.py pkg_stage "OPAirDrop-KSU-<版本>-OPD2515.zip"
```

打包前必须处理的三个坑（都已经踩过）：

| 坑 | 后果 | 处理 |
| --- | --- | --- |
| 沿用上游 `SHA256SUMS` | 上游清单含本机不存在的 `payload/kernel/qca_cld3_peach_v2.ko`，`verify.sh` 报 `Missing payload` → 安装中止 | 用 `regen_sums.py` 重算 |
| 把 `gms-unlock/{mounts.list,SHA256SUMS}` 打进包 | `customize.sh` 见到非空 `mounts.list` 就 `touch` 独立 `com.fei_ke.unlockcngms` 模块的 `disable`，新装用户被误禁用 | 打包前删掉；`gms-unlock/` 安装时本来会被整目录重建 |
| zip 里套了一层目录 | KernelSU 把 zip 直接解到 `modules_update/<id>/`，套目录会导致找不到 `module.prop` | `make_zip.py` 已保证平铺 |

`make_zip.py` 还会保留 `*.sh` 与 `system/system_ext/bin/mosey_server` 的 0755、其余 0644，并给文件名打 UTF-8 标志。

**等价性验证**（比刷机更快，也更可靠）：

```bash
# 设备全量哈希
adb shell 'su -c "cd /data/adb/modules/opairshare && find . -type f | sed \"s|^\\./||\" | sort | xargs sha256sum"' > dev.sha
# 与 zip 内条目逐项比对（Python 脚本见 git 历史或按下面思路自查）
```

判据：`仅设备有` 只允许出现 `gms-unlock/` 下的生成物；`仅包内有` 必须为空；`内容不同` 只允许
`module.prop`、`build-info.json`、`README.md`、`CHANGELOG.md`、`SHA256SUMS` 这五个元数据文件。

---

## 七、调试手册

### 7.1 先跑快照，不要一上来就翻日志

```bash
adb push port/padmini/tools/status-snapshot.sh /data/local/tmp/
adb shell 'su -c "sh /data/local/tmp/status-snapshot.sh"'
```

一次调用输出：环境、异常标志位、supervisor 存活与 ready、mosey 禁用状态与广告/发现字段、
驱动四个计数器、Wi-Fi 状态、`wonder0` 信道。**九成的假故障在这一屏就能定位。**

### 7.2 关键计数器字典

| 字段 | 含义 | 健康值 |
| --- | --- | --- |
| `opairshare_channel_state` | PAS 会话主状态 | `busy=0 fault=0 error=0 accepting=1 vdev=N freq=5745` |
| `opairshare_awdl_target_state` | AWDL 对端槽位 | `armed=1 fault=0`，每个 slot `created=1 mapped=1` |
| `opairshare_ba_stats` | Block-Ack 建立情况 | `setup_failed=0`；`tx_failed` 偶发可接受 |
| `opairshare_agg_stats` | 聚合吞吐 | `aggregates`/`msdus` 持续增长；`msdus/aggregates ≈ 4`（上限） |
| `opairshare_awdl_flow_state` | 完成驱动流控 | `enabled=1 errors=0` |
| `opairshare_native_rx_stats` | 原生 RX 工作队列 | `failed=0 aborted=0` |
| `opairshare_native_raw_wrong_vdev` | RX 分流错投 | `0` |
| `opairshare_aux_*` | 辅助 monitor 转发 | `seen == forwarded`，`dropped=0` |
| `passthru_sta_coexist` | 共存模式 | 空闲时 `0`，会话中 `3`；长期 `3` 会导致只看得见 5G |
| `passthru_awdl_allow_concurrent` | 并发闸门 | 有 STA 时 `N`，无 STA 时 `Y` |

### 7.3 假故障速查

| 症状 | 真因 | 处理 |
| --- | --- | --- |
| 弹 `send returned 13` | `13`=EACCES，mosey 被 `pm disable-user` 禁用 | `pm list packages -d \| grep mosey`，然后 enable |
| `reason=15` / `WRONG_KEY` 4 次握手超时 | 有人用 `cmd wifi connect-network` 传了错密码，**覆盖了已保存密码** | 在设置里重新输入密码；以后只用 `svc wifi disable/enable` |
| `control.sh start` 返回 `RC=9 Unrecognized provider transfer state` | 已完成的传输留在 `Active Transfers (N)` | 已在 `transfer-idle.sh` 修复；旧版本删掉该条即可 |
| `control.sh start` 返回 `RC=9 Another stack operation is running` | 被中断的 `control.sh` 仍占着 `stack.flock` | 扫 `/proc/*/fd` 找持有 `stack.flock` 且 cmdline 含 `control.sh` 的 pid，`kill -9` |
| `ps \| grep ui-lifecycle` 什么都没有，但会话正常 | 它的进程名是 `sh` | 扫 `/proc/*/cmdline`，或读 `$STATE/supervisor-ready` |
| 开机后一直不启动 | 上次启动失败写了 `$STATE/disabled`，`service.sh` **不会自动重试** | 清标志位 + `pm enable` + 重启 |
| 只剩 5G 热点可见 | `passthru_sta_coexist` 停在 `3` | 确认 insmod 参数为 `0` |
| `OPAIRSHARERE**A**UXSTOPFAIL: phase=sync status=-22` | `passthru_ndi_no_up=0` 会给辅助 monitor vdev 发 `VDEV_UP`，固件拒绝 | 保持 `passthru_ndi_no_up=1` |

### 7.4 开机链路

```
post-fs-data.sh  → bin/gms-unlock.sh
service.sh       → 等 sys.boot_completed → share-mode.sh → control.sh start
                    失败即 touch $STATE/disabled，之后不再自动重试
```

`startup-incomplete` 是"正在启动"的标记：如果开机时发现它还残留，`service.sh` 会直接判失败并写 `disabled`。所以**异常掉电或强杀可能导致下一次开机永久不启动**，恢复必须清标志位。

---

### P0 — 回调 APK 曾长期携带 5.36MB 全零的 classes2.dex

**这是本移植此前最严重、最隐蔽的缺陷。** 已发布并安装的回调 APK 里
`classes2.dex` 是 5,355,828 字节的 `0x00`：

```
原始 base-app-callback : magic="dex\n039"  file_size=5,355,824  class_defs=5279
已发布/挂载           : 前 32 字节全 0x00  file_size=5,355,828  class_defs=0
```

大小看起来正常（相差 4 字节），只查文件长度根本发现不了，必须读 dex 头。

**根因**：`apktool b` 复用了 `decoded_clean/build/` 里的旧缓存。日志只打
`Checking whether sources has changed...` 就跳到资源阶段，smali 根本没重编，
而缓存里那份是坏的（很可能是更早一次 OOM 留下的）。删掉 `build/` 后重建即正常：

```bash
rm -rf _dev/decoded_clean/build
java -Xmx4g -jar _dev/tools/apktool.jar b _dev/decoded_clean -o rebuilt.apk
# 必须校验：classes2.dex magic 为 "dex\n" 且 class_defs=5279
```

**为什么它长期没被发现**：应用照常运行。ART 没有 dalvik-cache 也没有 oat 目录，
坏 dex 被跳过而应用仍能从其余 dex 起来，所以现象是"能跑"但**所有针对 classes2 的补丁
全部失效** —— 包括 `byt.q(Z)` 的 autojoin 补丁。之前"补丁明明在、运行时却是 false"
的谜团就是它。

**加固**：`build/splice_dex2.py` 现在会校验三件事 —— 新 dex 必须是合法 dex、
`class_defs` 必须与原 dex 相等、拼接后除了 `classes2.dex` 不允许任何条目变化。
不满足直接报错退出，不会产出坏包。

### P0 — autojoin 的第二个写入点（进行中）

修好 dex 后确认补丁**已经生效**。强制重启 mosey 并立刻采样：

```
启动后立即: API name=AutojoinGlobal ... toggleState=true   tid=4752
8 秒后    : API name=AutojoinGlobal ... toggleState=false  tid=7337
```

`byt.q(Z)` 已被改成恒传 `true`，所以第二次（tid 7337）**不可能**经过 `byt.q`，
进程内还有第二条写入路径。两者 uid 都是 10048（mosey 进程）。
LSPosed 的 OShare 模块注入的正是这个进程，是首要嫌疑。

下一步验证（需一次重启）：临时关闭 OShare 对 mosey 的 LSPosed 作用域，
观察 `toggleState` 是否不再变成 false。若确认，则需在 OShare 模块侧处理，
或让模块用 root `app_process` 周期性地把 autojoin 置回 true
（模块已有 `session-wifi.jar` 这套 app_process 基础设施可复用）。

### P0 — 开机不自动连 WiFi：mosey 启动时关掉了系统全局 autojoin

**现象**：开机后 WiFi 不自动连接，但手动点一下能连上、且连上后稳定。

**不是网络被禁用**。`ZTE_8AFEC2`（netId 2）本身是正常的：

```
* ID: 2 SSID: "ZTE_8AFEC2" ... Currently Connected: true  User Selected: true
  NetworkSelectionStatus NETWORK_SELECTION_ENABLED
```

`dumpsys wifi` 里前两条 `NETWORK_SELECTION_PERMANENTLY_DISABLED` 属于 `XXU-STU-5G-6` 等学校网络，
**不要**只看前几处匹配就归因（我第一次就是这么错的）。

**真因**是全局 autojoin 在开机后被关掉：

```
10:36:29  mAutoJoinEnabled=true   mAutoJoinEnabledExternal=true
10:36:33  mAutoJoinEnabled=false  mAutoJoinEnabledExternal=false
```

调用者记录：

```
API key=5 API name=AutojoinGlobal: uid=10048 pid=18087 toggleState=false
```

`uid=10048` = `com.google.android.mosey`。mosey 在启动时调
`WifiManager.allowAutojoinGlobal(false)`，此后框架不再自动连接；手动连接属于用户主动请求，
不受 autojoin 限制，所以"能连但不自动连"。

**为什么表现为时好时坏**：开机时 WiFi 能否自动连，取决于它是否在 mosey 关掉 autojoin **之前**
完成关联 —— 这是一场竞速。赢了就正常，输了就得手动连。

**已确认的事实**（排查到这一步为止）：

| 检查项 | 结果 |
| --- | --- |
| 挂载的回调 APK | `callback_system_sha=2c76245c…`，正是我们打补丁那份 |
| 运行中 APK 的 `classes2.dex` | `8f400757…`，与 `base-autojoin-patched.apk` 一致 |
| 全 APK 的 `allowAutojoinGlobal` 调用点 | 只有 `smali_classes2/byt.smali:1010` 一处，已插 `const/4 p1, 0x1` |
| OShare LSPosed 模块是否碰 autojoin | 否（其 dex 里没有任何 autojoin 字样） |

**矛盾点（未解决）**：补丁在、调用点唯一、模块不碰，但运行时依然被写成 `false`。
尝试反编译运行中的 APK 回验方法体时，apktool 解码不完整（只产出 648 个 smali，
`smali_classes2/byt.smali` 都不存在），所以**证据链断在这里，不能下结论**。

**方案 A（脚本层）已实测，无效 —— 不要再试**

试过的做法：在 `ui-lifecycle.sh` 主循环里加看门狗，检测 `wifi_state=1` 且 `wlan0` 无地址时
执行 `svc wifi disable; sleep 3; svc wifi enable`（限速 45 拍）。

结果：看门狗按设计触发 3 次，WiFi **一次都没回来**。原因：

```
mAutoJoinEnabled=false  mAutoJoinEnabledExternal=true
```

`mAutoJoinEnabled=false` 时框架不会自动选网，重启 radio 只是重新扫描，永远不会自动关联。
而这个值是框架内部状态，**shell 侧没有任何 API 可以改回**，所以脚本层无解。

两个相关实测结论：

1. **开机顺序本来就是对的**：`control.sh:320-332` 已等 `Supplicant state: COMPLETED`。
   实测 `STA_ASSOCIATED elapsed_ms=27880` → `PROVIDER_START_BEGIN elapsed_ms=35910`。
   开机时 STA 是**连上了**的（这点容易误判）。
2. **掉线发生在会话 prepare 之后**：STA 关联成功后，模块自己的 `coex-session.sh prepare`
   把 STA 断开重连，此时 autojoin 已被关掉，于是再也回不来。用户感知为"打开分享就断网"，
   但实际触发点是模块的会话准备，且开机后接收会话是常驻的，所以看起来"一开就断"。

**方案 B（应用层）有必要，而且比之前更可行**

新证据：重启后 `mAutoJoinEnabledExternal=true` —— 说明我们那个
`byt.q(Z)` 的 `const/4 p1, 0x1` 补丁**确实生效了**（外部开关被稳定保持为 true）。
之前的"补丁在但仍是 false"的矛盾由此解开：补丁挡住了 external 那一路，
但内部 `mAutoJoinEnabled` 还有**第二个写入点**，它被单独置成 false。

所以 B 的目标已经收窄为：**找出把内部 `mAutoJoinEnabled` 置 false 的那条路径**并拦掉。
排查建议（按代价排序）：

1. 先确认是否与屏幕状态/省电相关：亮屏灭屏各采样一次 `mAutoJoinEnabled`，看是否跟随变化。
   若跟随，说明是 `WifiConnectivityManager` 的省电路径，需要在应用侧或设置层关闭。
2. 若与屏幕无关，反编译运行中 APK，全量搜 `setAutoJoinEnabled` /
   `CMD_AUTO_JOIN` 相关调用，定位第二个写入点。

**做 B 之前必须先解决工具链问题**：上次 `apktool d` 解运行中的 APK 只产出 648 个 smali
（`smali_classes2/byt.smali` 都不存在），解码不完整导致无法回验方法体。
重建 APK 后**必须**反编译自己产出的 dex 确认 `const/4 p1, 0x1` 真的在里面，再部署。

**已排除的干扰项**：`settings put global captive_portal_mode 0` 对"不自动连"这个症状无关。
它是为另一件事准备的（学校网络因无外网验证失败被永久禁用），保留无害，但**不要**把它当成此问题的修复。

### P0 — `passthru_sta_coexist` 只能写 3，写 2 会丢 WiFi

`coex-session.sh` 写 `mode=3`，而随包驱动 `wlan_policy_mgr_opairshare_sta_coexist.h` 只定义 0/1/2：

```c
policy_mgr_opairshare_sta_coexist_enabled() -> mode == 1 || mode == 2
..._sta_freq_allowed(sta == pas)            -> mode == 2
```

两种取值都实测过，没有一个完全正确：

| 取值 | WiFi | 2.4G 扫描 | 广播 |
| --- | --- | --- | --- |
| 3（当前） | 稳定，会话跨 Wi-Fi 开关存活 | **丢失**，只剩 5745 | 可用 |
| 2 | 会话重建后 STA 无法重新关联，Wi-Fi 掉 | 恢复（7 个 2.4G + 18 个 5G） | 不可用 |

原因：mode 2 的语义是 "DBS plus same149 SCC"，而本机 `dbs=0 sbs=0` 没有 DBS。
**真正的修法在内核**：让 header 承认 3 = "same149 SCC without DBS"，
即 `enabled()` 增加 `mode == 3`、`sta == pas` 分支增加 `mode == 3`。改完需重编模块。

**连带坑（已修）**：`common.sh` 的 `kernel_matches()` 曾把 `passthru_sta_coexist` 的值
写死为 `^(0|3)$`，改成 2 后它会判定"驱动身份变了"，`ui-lifecycle.sh` 立刻
`exit 6` 退出且不打任何别的日志。现在接受 `0|1|2|3` —— 这是可调参数，不该参与身份判定。

### P0 — 部署脚本必须原子替换

用 `cp -f` 覆盖设备上的脚本会**先截断再写入**。supervisor 恰好在这个窗口调用该脚本时，
会读到半截文件并报 `syntax error: unexpected ';;'`，随后把 mosey 禁用、会话释放。
实测踩到过一次，排查了很久才发现不是代码问题。

正确做法（同目录 `mv` 是原子的）：

```bash
adb push x.sh /data/local/tmp/
adb shell 'su -c "B=/data/adb/modules/opairshare/bin
  cp -f /data/local/tmp/x.sh $B/.x.new && mv -f $B/.x.new $B/x.sh && chmod 755 $B/x.sh"'
```

---

## 七点五、干净安装流程（含必须两次重启）

实测通过的完整流程：

```bash
# 0. 推送发行包并校验传输
adb push OPAirDrop-KSU-v2.0.0-padmini-OPD2515.zip /data/local/tmp/opairshare-v2.zip
adb shell 'su -c "sha256sum /data/local/tmp/opairshare-v2.zip"'   # 对比发布页的哈希

# 1. 卸载旧模块（会执行 uninstall.sh：control.sh stop + callback.sh restore）
adb shell 'su -c "/data/adb/ksud module uninstall opairshare"'
adb reboot          # 必须重启，KSU 在此步真正移除并还原原厂驱动

# 2. 清状态目录（uninstall.sh 不删它）
adb shell 'su -c "rm -rf /data/adb/opairshare"'

# 3. 安装
adb shell 'su -c "/data/adb/ksud module install /data/local/tmp/opairshare-v2.zip"'
adb reboot          # 第一次重启：应用模块、挂载 system 覆盖

# 4. 再重启一次
adb reboot          # 第二次重启：LSPosed/OShare 作用域与回调 APK 挂载才真正生效
```

**为什么必须两次重启**：第一次重启后 `ksud` 只完成了模块目录迁移与 system 覆盖，
`install-oshare.sh` 配置的 LSPosed 作用域和 `callback.sh` 挂载的回调 APK 还没生效。
只重启一次时的典型现象是：`PAS accepting=1`、`ReceiveProvider isReceiveActive=true`，
但 `mDNS advertising: false` 且怎么重建都不亮。第二次重启后 **16 秒内**广播即亮起。

**验收判据**（全部满足才算装好）：

```
module          = <目标版本>
标志位           = 无 disabled / restoring / startup-incomplete
supervisor      = 进程存活，supervisor-ready 的 pid 一致
mosey           = 未被禁用，Receive provider mDNS advertising: true
driver          = accepting=1 freq=5745, armed=1 fault=0, slot created=1 mapped=1
ba/agg          = setup_failed=0，aggregates 在增长
flow            = errors=0
wifi            = 有 IP（若为空见下面的坑）
```

**踩坑**：`customize.sh` 里是 `ui_print "- OPAirDrop v$(sed ... version=)..."`，
而 `module.prop` 的 `version` 字段本身带了 `v` 前缀，安装日志会显示成 `vv2.0.0-padmini`。
纯显示问题，不影响功能；下次发版把 `version=` 里那个 `v` 去掉即可。

**踩坑**：干净安装本身不会修复 Wi-Fi 的 `DISABLED_AUTH_FAILURE` 状态（AOSP 在多次认证失败后
会把该网络停止自动连接）。`cmd wifi` 没有重置该状态的子命令，只能在系统设置里点一下该网络重新连接。
若 `advertising` 在 Wi-Fi 断开时变成 false 是预期的：`coex_wifi_read()` 会把 class 判成 `disconnected/disabled`，
supervisor 随即 suspend 会话（`COEX_WIFI_SUSPENDED reason=wifi_disabled`）。

---

## 七点六、传输性能调优记录（v2.0.2 完成，其余全部证伪）

测试方法：`tools/bench.sh`，同一台 iPhone、同一个约 100MB 文件，每次只改一个参数。
所有运行的自然波动约 ±5%（实测 2608 / 3143 / 3090 / 3060 KB/s），**低于该幅度的差异不算收益**。

| 参数 | 取值对比 | 结果 | 结论 |
| --- | --- | --- | --- |
| `passthru_awdl_collect_us` | 1000 → **2000** | avg **2608 → 3143 KB/s（+20%）** | ✅ **已定档并随 2.0.2 发布** |
| `passthru_awdl_collect_us` | 2000 → 4000 | 3060 KB/s，流控 stop/wake 5 → 32 | ❌ 越过拐点 |
| `passthru_awdl_capacity` | 32 → 64 | 1131 KB/s（比默认还低） | ❌ 在途深度不是杠杆 |
| `passthru_awdl_lowmark` | 16 → 32 | 随 capacity 一起无效 | ❌ |
| `passthru_awdl_tid` | -1 → 100（轮转 8 TID） | 3090 KB/s，stop/wake 5 → 43 | ❌ 固件队列不按 TID 分片 |
| 带宽 20 → 40MHz | 打补丁放行 | 3367 KB/s（+7%，噪声级），stop/wake 150 | ❌ 收益不成立，已回滚 |

**有效机制（collect_us）**：窗口从 1ms 拉到 2ms 后，更多 MSDU 合进同一个 A-MSDU ——
单子帧聚合从 10.6% 降到 7.6%、满 5 子帧的从 47.8% 升到 69.4%，
每帧字节数 6192 → 6740，在帧率不变的前提下直接抬高吞吐。

### 架构性上限（为什么 iPhone↔iPhone 快十倍）

带宽实验给出了决定性证据：**物理层翻倍只换来 2% 的每帧字节数和 13% 的帧率**。

```
真正的瓶颈 = 每帧一次"主机 → 固件"的 WMI 提交，约 2ms/帧
而该帧的空中时间只有 0.3ms
```

加宽信道缩短的只是那 0.3ms 里的一部分，2ms 的主机往返一分不少。

| | iPhone ↔ iPhone | pad → iPhone |
| --- | --- | --- |
| 协议栈 | 苹果原生 AWDL，**固件内实现** | **PAS 主机桥**，主机拼包 |
| 带宽 | 80MHz | 20MHz（mosey 硬编码） |
| 空间流 | 2×2 | 1×1 |
| 聚合 | A-MPDU + A-MSDU | 仅 A-MSDU |
| 帧提交 | 固件流水 | 每 MPDU 一次 WMI 调用 |

**这是 PAS 方案的架构上限，靠调参跨不过去。** 唯一可能突破的方向是 A-MPDU
（让固件一次聚合多个 MPDU、摊薄逐帧开销），但需要改驱动 TX 路径，且固件是否配合未知。

### 带宽补丁的技术细节（已实现过，供后续参考）

降级点不在驱动，而在 `payload/native/libopairshare_channel.so`（由 **mosey_server** 加载）：

```asm
0x53d8  mov  w11, #0x1671     ; 5745
0x5410  cmp  w9, #2           ; 请求的是 2(40MHz) 吗
0x5418  strh wzr, [x8]        ; ★ 改写成 0(20MHz) —— 就是这里
0x5434  bl   log              ; 打印 "SET_FREQUENCY ... bw=2->0"
```

补丁：文件偏移 `0x1418`，`1f010079`(strh wzr,[x8]) → `1f2003d5`(nop)。
生效判据看 dmesg：`SET_FREQUENCY: freq=5745 MHz, bandwidth=2` + `[wondertap] Channel: ... Bw=2`。

**注意**：`iw dev wonder0 info` 永远显示 20MHz no-HT —— 那是 wonder.ko 的 monitor 接口，
**不能用来判断 PAS 数据通路的带宽**，看它会误判补丁无效。

前提条件（已验证满足）：AP 需为 40/80MHz。本机 AP 是 80MHz、STA 关联 ch149/80MHz/center 5775，
所以 PAS 加宽属于"对齐已有宽度"。若 AP 只有 20MHz，强制 40MHz 会破坏共存。

---

### P0 — Wi-Fi 关闭 + PAS 武装 = 扫不到任何网络（死锁）

**现象**：设置里搜不到任何 Wi-Fi，也无法手动选网。用户感知为"Wi-Fi 消失了"，本能反应是重启。

**机制**：两条已知事实叠加成死锁。

1. `wlan_hdd_scan.c:539` —— 只要 PAS vdev 存在而 STA 未关联，扫描请求**整条被拒**
   （`Passthru mode active - rejecting scan req`），所以列表是空的。
2. 模块启动时为换驱动会 `svc wifi disable`，若恢复没生效，radio 就一直关着。

于是：radio 关 → 没有连接 → PAS 已武装 → 扫描被拒 → 无法选网 → 永远连不上。
**必须先有连接才能武装会话；一旦会话武装而连接又丢了，就再也扫不到网。**

**`wifi-before` 快照的坑**：`$STATE/wifi-before` 是**启动那一刻**的快照，不是用户偏好。
如果上一次关机时 Wi-Fi 是关的，这个值就是 0，于是以后每次启动模块都认为"用户不要 Wi-Fi"，
即使后来手动打开过也不会更新它。这次就是这个情况：`wifi-before=0`、`settings wifi_on=0`。

**已加的保护（[port-O]）**：`ui-lifecycle.sh` 主循环里，若 `wifi-before=1` 而 `wifi_state=0`，
就重新 `svc wifi enable`（限速 20 拍）。**但它对上面那个场景无效** —— 因为 `wifi-before` 本身就是 0，
条件不成立。它只覆盖"启动时 Wi-Fi 是开的、但恢复失败"这一类。

**眼下有效的恢复手段**：`svc wifi enable`（有保存的网络就会自动连，因为 autojoin 已被 [port-M] 保住）。
实测 `svc wifi enable` 后 24~36 秒连上，之后 PAS 会自动重新武装。
若 `svc wifi enable` 也无效，才需要重启。

**真正的修法（未做）**：radio 关闭期间应当**释放 PAS 会话**，让扫描恢复；Wi-Fi 回来后再重新武装。
目前会话只做"准入释放"（suspend），PAS 仍是 armed，所以扫描照旧被拒。

---

## 七点七、传输速率调优第二轮（v2.0.8 完成，架构天花板已确认）

### 全部杠杆与实测结果

测量方法：pad → iPhone，同一份 100 MB 文件，`opairshare_agg_stats` 每秒采样，
用 1 秒增量算速率、用 `aggregates` 增量算提交间隔。

| 杠杆 | 取值 | 结果 | 结论 |
| --- | --- | --- | --- |
| `passthru_awdl_backpressure` | 1 → **0** | 2.33 → **2.75 MB/s**（+18%） | ✅ 已固化进 v2.0.8 |
| `passthru_awdl_capacity` | 32 → 64 | 2.75 → **2.34 MB/s**（−15%） | ❌ 并发不是杠杆 |
| `passthru_awdl_rate_mbps` | 54 → **6**（降 9 倍） | 2.75 → **2.75 MB/s**（无变化） | ❌ 该参数在 `phy=3` 下不生效 |
| `passthru_awdl_amsdu_max/bytes` | 5/7935 → 8/11454 | insmod 直接失败 | ❌ 硬范围 2..5 / 128..7935，已顶格 |
| 信道宽度 | 20 → 40MHz | +7%（流控抖动 30 倍） | ❌ 噪声内 |

累计：**1.25 → 2.75 MB/s（2.2 倍）**。

### `opairshare_tx_metrics` 直方图的正确读法（关键）

分桶上限（`wma_opairshare_metrics.h:32`）：
`100µs, 500µs, 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 1s`

实测（17,535 次提交）：

```
wmi_prepare  bins=0,0,0,108,861,14019,2315,206,27   ← 14019 次落在 10–25ms
queue        bins=42953,7341,4250,20755,…            ← 绝大多数 ≤100µs，几乎不排队
prepare/call                                          ← 12µs / 27µs
peak_native_live = 20
```

**注意一个容易算错的陷阱**：用「吞吐倒数」算出的 2.36 ms 是**提交间隔**，不是单次延迟。
单次 `wmi_prepare` 是 **10–25 ms**，两者差 8 倍，说明有约 8 个提交同时在飞。
早期据此得出"每次提交有 2ms 固定开销"的结论是错的，实际形态是"流水线并行但并行度不够"。

### 为什么加并发也不行

`capacity` 翻倍后聚合/秒从 424 降到 366 —— 多塞进去的帧只增加排队和介质竞争。
结合 `rate=6` 对吞吐毫无影响（说明离速率上限极远），瓶颈定位为：

> **固件在 WMI mgmt-tx 通道上就是"一次一个 TXOP"，主机侧怎么调都进不去。**

### A-MPDU 判定：当前架构不可行

AWDL 数据帧走 `WMI_MGMT_TX_SEND_CMDID`（`wmi_unified_tlv.c:5210/5231`），
**一个 WMI 命令只带一个 802.11 帧（一个 MPDU）**，没有 MPDU 列表、没有 BA/TID 字段。
所谓"5 个 MSDU 聚合"是主机在一条 MPDU 内拼的 A-MSDU，不是 A-MPDU。
且 BA 只有接收方向（`wma_opairshare_awdl_ba.h` 全是处理对端 ADDBA），发送侧没有块确认会话。

要 A-MPDU 必须：把 AWDL 数据从 mgmt 通道改到数据面（`ucfg_dp_start_xmit`，
`wlan_hdd_tx_rx.c:676` 已有 fallback 分支）+ 新建我方 ADDBA Request/Response + 挂 TID 队列，
让固件的 TCL 去聚成 A-MPDU。**这是重做 TX，不是开关。**

### 外部参照

`retropineaple/ForbiddenItlwm`（黑苹果 AX211，给 macOS 提供真实 AWDL radio，由 Apple 栈驱动）
实测 Mac→iPhone **约 22 MB/s**，条件是 **ch149 @ 80MHz**；iPhone 在别的 5G 信道约 15，
该信道繁忙约 6。差距来自：Apple 栈原生 A-MPDU + 80MHz + 无逐帧主机往返。

### 结论

调参阶段结束。想再上一个数量级只能重做 TX 路径（数据面 + TX BA），
建议作为独立里程碑，不要在主力设备上边用边改 —— BA 配错的表现是"能连但大量重传"，极难定位。

---

## 七点八、第三轮实测：瓶颈归因终论（TX 调查收档，2026-11-12）

数据来源：`metwatch.sh`（30s 周期被动采样 `opairshare_tx_metrics`/`opairshare_agg_stats`）
+ `speed-history/records.jsonl` 交叉核对。**注意：records.jsonl 的 `bps` 字段实为字节/秒**，
`average_tx_bps=956899` 是 0.96 MB/s，别按 bit 算。

### 实测数据（4 次发送 + 1 次大接收）

| 时间 | 方向 | 数据量 | 时长 | 平均 | 峰值 | wmi_prepare 均值 | 在飞 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 19:45 | pad→iPhone | 110 MB | 90s | 1.8 MB/s | 2.6 | 24.9 ms | 5.4 |
| 19:48 | pad→iPhone | 65 MB | 32s | 2.0 MB/s | 4.2 | 21.1 ms | 3.8 |
| 20:11 | **iPhone→pad** | **337 MB** | 144s | **2.35 MB/s** | **5.46** | — | — |
| 20:18 | pad→iPhone | 66.9 MB | 70s | 0.96 MB/s | 3.51 | **5.6 ms** | **0.8** |

20:18 之前那次 241 秒 61k 次"提交"是对端发 337MB 时 pad 的 TCP/协议小帧（每帧约 10B），
不要当成发送数据。

### 归因闭环（悬案的最终答案）

七点七遗留的问题是：单命令 10–25ms 到底是**固件串行**（情况 A）还是**等 AWDL 窗口**（情况 B）。
本轮 20:18 的传输给出了判别证据：

1. **空载时单命令只要 5.6ms**（应用给得慢、在飞仅 0.8）→ 窗口等待很短，**情况 B 排除**；
2. **灌满时在飞稳定 ~5、每个 25ms 总时延** → 5 个命令在固件里排队，每 5ms 消化一个 →
   **固件串行上限 ≈200 命令/s**，情况 A 确认；
3. 数学闭环：200 命令/s × 每命令 1×A-MSDU(≈6KB) ≈ **1.2–1.4 MB/s 持续、3.5–4.2 MB/s 峰值**，
   与全部 TX 实测吻合；
4. 佐证：`capacity` 32→64 实测 −15%（并发深度被固件卡在 ~5）；RX 方向（对端原生栈）
   均值 2.35 / 峰值 5.46 MB/s，**不对称完全出在本机 TX mgmt 路径**。

### 收档结论

> 瓶颈 = 固件 `WMI_MGMT_TX_SEND` 串行处理 ≈200 命令/s。主机侧一切调参（并发/速率/A-MSDU）
> 均已顶格。加 worker 并发收益封顶在固件深度 ~5，无意义。**唯一出路 = 七点九的数据面搬迁。**

---

## 七点九、Step 3 设计：AWDL 数据面搬迁（TCL）+ 我方 TX BA

**目标**：把 AWDL 数据帧从"一命令一帧"的 mgmt 通道搬进数据面（TCL → 固件 TX 环形描述符），
预期 2–4 倍以上（参照 RX 方向 5.46 MB/s 峰值与 Apple 栈 22 MB/s 的差距空间）。

### 3a 免编译探针结果（2026-11-12 20:53，阴性）

调查发现 3a 有一个零成本探针：`passthru_awdl_wmi_raw` 是 0644 运行时可写参数，翻成 N
即可让 AWDL QoS 数据帧落入既有 `ucfg_dp_start_xmit → dp_tx_send_passthru` 路径
（action/同步帧不受影响照走 mgmt bridge），peer 前置也齐（`awdl_target.h` 已建
NAN data peer + FW MAP + AUTH）。

**实机结果：失败，且与 SM8750 历史完全一致**（"原生 TCL 数据路径中的 AWDL 单播
持续停留在提交阶段"，见 `docs/SM8750-AWDL.md`）。证据：
- 翻参后 13.2 秒内 `sent_bytes` 仅 986（协议握手字节，数据一帧未出）；
- metwatch 的 TX 计数只增加 action 帧（+23），无任何数据帧完成；
- mDNS 走 AWDL 数据帧，TX 一死两侧发现互相消失（分享页搜不到 iPhone）；
- 无任何内核报错、无 fault 标志——**帧在 TCL 提交后被静默吞掉**。
- 翻回 Y 立即恢复（mgmt 路径完好，会话 fault=0）。

结论：**"翻参数免费搬家"路线关闭**。数据帧能进 TCL 但到不了对端，死点在 DP/固件
侧（候选：`dp_tx_send_passthru` 的 txrx_peer 查找、raw encap 模式不匹配、
wonder txd 未被写入导致 TID 分类异常、固件对 NDI vdev 单播的 AST 缺失）。
下一步需要**带插桩的驱动重编**（在 `dp_tx_send_passthru`/`dp_tx_send_msdu_single`
路径加 drop-point 日志定位死点），预算 1 次重启。

### 现状关键代码位置

| 位置 | 作用 |
| --- | --- |
| `wlan_hdd_tx_rx.c:647` `hdd_hard_start_xmit_passthru()` | 分发点：bridge 返回 1=mgmt 路径、2=BUSY、**0=落入 `ucfg_dp_start_xmit()`（数据面 fallback 分支已存在）** |
| `wma_opairshare_pas_mgmt.h:1066` `opairshare_bridge_worker()` | 现行 TX：组 A-MSDU 后经 `wmi_mgmt_params` 单命令提交 |
| `wma_dev_if.c` | `WMI_VDEV_TYPE_WIFI_PASSTHRU → WLAN_PEER_NDP`（NDI 映射已就位） |
| `wma_opairshare_awdl_ba.h` | 只处理**对端**发起的 ADDBA（iPhone TX 方向）；我方 TX 侧无块确认会话 |

### 分阶段设计（每阶段独立可回滚：模块参数默认 0）

**新增参数** `passthru_awdl_data_plane`（0=现状，1=数据面实验）。

**3a — 数据帧改走 DP（不带 BA）**
- 在 `opairshare_pas_mgmt_xmit()` 入口分类：AWDL action/同步帧仍走 mgmt 路径（保住发现能力），
  QoS 数据帧改为返回 0 落入 `ucfg_dp_start_xmit()`；
- 帧转换：剥 radiotap + 802.11 头，重建以太网头（dst=addr1、src=addr2），NDI vdev 的
  DP 会做 802.3→802.11 QoS 重封装并**由固件分配 seq**；
- 前置：对 iPhone MAC 在 pas vdev 上建 DP peer（WMI peer create，复用 NDI 映射；
  peer 类型 NDP）——没有 peer，`dp_tx` 查不到 RA 直接丢帧；
- 预期收益：TCL 描述符环吞吐远超 200 cmd/s，即便无 A-MPDU 逐帧 ACK 也应显著提速。

**3b — 我方 ADDBA Request（启用 A-MPDU）**
- 会话武装时对 TID 发 ADDBA Request，iPhone 回 Response 后 TCL 的 tid 队列开始聚合；
- 已有 `passthru_awdl_tid` 诊断覆写参数，TID 选择直接复用其取值；
- 与对端 ADDBA（RX 方向）并存不冲突，方向相反。

**3c — 速率解耦**
- 同步帧维持 mgmt 路径的固定 6 Mbps；数据帧让固件 rate adapt（当前 `phy=3` 固定速率
  是 mgmt 路径的约束，数据面不受此限）。

### 风险与未知（按优先级）

1. **AWDL 可用窗口同步**：DP 不知道 16ms 窗口语义，固件是否会把帧缓存到 peer PS 缓冲、
   等在信道时发？NDI 本身有省电缓冲语义，是最接近的既有机制，但**未验证**；
2. iPhone 对重封装帧的接受度：QoS 头细节、addr3/addr4、seq 分配方式与 mosey 手工帧的差异；
3. PAS vdev 的 TCL 使能与 NAN datapath 功能位（`wmi_service` 位需逐项确认）；
4. 帧转换丢失 AWDL 特有字段（如有）导致对端静默丢弃。

### 验证方案

- 灰度：`passthru_awdl_data_plane=1` 仅影响数据帧，出问题 `=0` 免重启回落（insmod 参数；
  运行时切回需重载驱动栈，走 `control.sh stop/start`）；
- 指标：metwatch 继续跑，看 `wmi_prepare` 样本量（数据帧应大幅减少）、`agg` 计数停走、
  `speed-history` 新记录的 avg/peak；
- 对端观测：iPhone 侧无抓包条件，用传输完成率 + `status3`（重传/失败）代替；
- **一次重启预算**：编译 → `ksud` 安装 → 重启验证，不在主力使用时段做。

### 建议节奏

独立分支开发（`padmini/step3-data-plane`），先做 3a 的最小闭环（分类 + 帧转换 + peer 建立），
iPhone 能收到数据帧（哪怕速率没提升）就是里程碑；3b/3c 在 3a 稳定后推进。
**不动主力发行包**，实验版单独打 zip。

---

## 七点十、2026-11-12 夜：`control.sh stop` 死锁、恢复过程与两处修复

这一节记录的是一次**把设备网络栈打死**的事故，以及从中修掉的两个真实缺陷。事故不是
AirDrop 功能问题，而是模块卸载顺序问题，任何人在本机反复 `stop/start` 都会撞上。

### 事故链（时间来自设备 `dmesg` 与 `ps` etime）

1. 21:53 `control.sh stop` 第一次执行，返回 **rc=6**，栈完全没动（模块、接口全在）。
2. 定位：`stop_native()` 里 `framework service check` 报 `found`，但 `mosey_server`
   早已被前面的实验 `kill -9`。servicemanager 仍保留包 manifest 声明的条目，于是
   `service call … i32 1 i32 4` 返回异常 → `return 6` → `restore_owned` 整体中止。
   **驱动仍是补丁版、WiFi 仍开着、mosey 已死**：半残状态。
3. 打 `[port-AD]` 补丁（无进程则跳过 binder call）后重试，这次跑过了 `stop_native`，
   卡在 **`rmmod wonder`**，一卡就是几分钟。
4. 内核栈定格：

```
rtnl_lock+0x18/0x24
unregister_netdevice_notifier+0x40/0x17c
wonder_ssr_exit+0x1c/0x38 [wonder]
wonder_mac80211_exit+0x34/0x50 [wonder]
wonder_remove → platform_remove → cleanup_module [wonder]
__arm64_sys_delete_module
```

5. `ps` 的 D 状态列表印证是**锁死而非慢**：

| PID | wchan | 进程 |
| --- | --- | --- |
| 16252 | `rtnl_lock` | wpa_supplicant（原厂） |
| 17454 | `rtnl_dumpit` | `ip -o link` |
| 18996 | `rtnl_lock` | `kworker/u32:0+ipv6_addrconf` |
| 20709 | `rtnl_lock` | `rmmod wonder` |

   `rtnl_lock` 的持有者再没释放，后续所有 netdev 操作（含框架 Wi-Fi 恢复）全部堵死。
6. 21:59 强制重启（`adb reboot`）。重启后 `qca_cld3_wcn7750` 回到原厂
   **13520896** 字节，Wi-Fi 自动连回 `ZTE_8AFEC2`、780 Mbps，网络栈完全恢复。

### 根因

`restore_owned()` 原顺序是 **先 `rmmod wonder`，后 `svc wifi disable`**。此时原厂
`wpa_supplicant` 仍在跑并持有 `rtnl_lock` 做 netdev 重配，而 wonder 的退出路径
`wonder_ssr_exit → unregister_netdevice_notifier` 要同一把锁 —— 一个等锁、一个持锁
不放手，`rtnl_lock` 永久泄漏。**在 netdev 活跃时卸载 mac80211 兼容层**是这次事故的
直接原因，与 AirDrop 数据面无关。

### 修复（已提交，`port/padmini/scripts/control.sh`）

| 标记 | 位置 | 内容 |
| --- | --- | --- |
| `[port-AD]` | `stop_native()` | `pidof mosey_server` 为空时跳过 binder stop，只打印 `NATIVE_ABSENT`，不再 `return 6` |
| `[port-AE]` | `restore_owned()` | 把 `svc wifi disable` / `wifi_wait 0` / `sleep 6` / `pause_wifi_hal` **提到 `rmmod wonder` 之前**，先摘掉竞争持锁者再卸模块 |

设备上已同步到位（control.sh md5 `6fda3def230db094de0def3dd6a31ac6`，`sh -n` 通过）。

### 诊断时的两个环境坑（下次别再踩）

- **本 ROM 没有 `/system/bin/framework`**。`control.sh` 里能写 `framework xxx` 是靠
  `common.sh` 的 `framework()` 函数把它映射到 `/system/bin/cmd|svc|service|pm|am`。
  在 `adb shell` 里直接敲 `framework` 只会得到 `inaccessible or not found`（rc=127），
  排查时必须改用 `cmd` / `svc` / `service`。
- `su -c` 下的 PATH 含 `/system/bin`，但**不含脚本里 source 的函数**，所以任何
  “命令明明在脚本里能跑” 的疑问，先确认它是函数还是二进制。

### 与 Step 3 的关系

这次死锁发生在验证 `passthru_dp_tx_raw`（3a 轮 3，raw 描述符路由）之前的卸载环节，
**轮 3 驱动本身没有部署过**。恢复后设备处于 `disabled` 标记 + 原厂驱动状态，
栈不会在开机时自动拉起，需要时 `control.sh start` 即可。

---

## 八、每次改动后的验证清单

1. `status-snapshot.sh` 全屏过一遍，异常标志位为空、`disabled=0`
2. `accepting=1`、`freq=5745`、`fault=0 error=0`
3. `armed=1`，所有 slot `created=1 mapped=1`
4. `ba setup_failed=0`，`agg` 计数在增长
5. `mDNS advertising: true`，`targets≥1`
6. WiFi 有 IP，且与 PAS 同频（`wonder0` 应等于 `freq` 换算后的信道）
7. 真机传一次文件，观察 `msdus`/`bytes` 增量
8. 开关一次 Wi-Fi，两侧都能恢复

---

## 九、未完成事项

### P0 — 息屏会杀掉接收广播，且不会自愈（当前最影响可用性）

**已确认的根因（两次独立复现）**：**屏幕关闭**会让 mosey 释放 `ReceiveProvider` 上下文，
`isDiscoveryActive` 与 `isReceiveActive` 双双变为 `false`，mDNS 广播随之停止。此后**亮屏也不恢复**。

```
00:28:30  adv=1（被手动重建后）
00:29:43  screen_toggled=0  熄屏
00:32:44  adv=0  screen=Dozing  ReceiveProvider: isDiscoveryActive=false isReceiveActive=false
```

关键点：**不是进程被杀**。事件日志显示该时段没有任何 `am_kill`：

```
10-27 00:26:33 am_kill [.. com.google.android.mosey,200,stop .. due to from pid 15599,196880]   ← 这是我自己 force-stop 造成的
```

**为什么亮屏不自愈**：`ui-lifecycle.sh` 主循环里，UI 会话只在**标记文件不存在时**才创建：

```sh
if [ "$foreground" = open ] || [ "$receive_eligible" = 1 ]; then
    if [ ! -e "$STATE/ui-session" ]; then        # ← 只在标记缺失时重建
        ... coex-session.sh prepare ... provider.sh ensure ...
        boot_id > "$STATE/ui-session"            # ← 写上就永不失效
```

息屏销毁 UI、上下文失活，但 `ui-session` 标记存活，于是循环认为会话仍在、再也不重建。
`control.sh start` 之所以有效，是因为 `passive_ui_baseline` → `restore_session_wifi` 里有
`rm -f "$STATE/ui-session"`（`control.sh:70`），顺手把标记清掉了。重启之所以有效，是因为
`retire_old_ui_state()` 会把跨启动周期的 `ui-session` 移走。

**已验证无效的三条**（都实测过，别重复试）：

| 尝试 | 结果 |
| --- | --- |
| 单独把 `debug.opairshare.receive.ready` 做 0→1 下降沿 | 20 秒内广播不恢复。失活发生在 mosey 的 controller 上下文层，不在属性层 |
| `am force-stop` + `provider.sh ensure`（播完广播仍在的旧 provider） | 换成新 pid（15740 / 13612 两次），`adv` 仍为 0，40 秒内不恢复 |
| 只跑 `provider.sh ensure` | 它只判断"服务是否存在"，服务在就什么都不做 |

**已验证有效，但慢**：删掉 `$STATE/ui-session` 后再 `control.sh start`，广播恢复，**实测 63 秒**。

**已尝试但失败的修复（已回滚，勿直接复用）**：给 `ui-lifecycle.sh` 加 `[port-J]` 看门狗，
在亮屏且 `mDNS advertising: false` 连续 3 个采样后 `rm -f "$STATE/ui-session"` 触发重建。
检测**生效**（日志出现 `Receive context lost while awake; invalidating ui-session for rebuild`），
但**重建没有完成**：`ui-session` 被删掉后一直没被重建，广播 184 秒未恢复。
当时日志里有 `COEX_WIFI_SUSPENDED reason=wifi_disconnected` 反复出现（STA 已断），
无法区分是"重建路径本身失败"还是"Wi-Fi 断开导致 `receive_eligible` 掉到 0"。
**下一步必须先在一个 Wi-Fi 稳定连接、且 `adv` 已知为真的环境里重做这个实验**，
并同时打印 `receive_eligible`、`foreground`、`coex_recover` 三个分支条件，才能定位卡在哪一步。

**产品层面的现实**：当前接收广播只在**亮屏**期间有效。
因此真正的解决方案有两条，代价差异很大：

1. **保活**：在"接收常驻"时持有 partial wakelock 或 `svc power stayon true`，
   让屏幕不灭 —— 简单、立刻可用，代价是耗电与屏幕常亮。
2. **治本**：让 mosey 在息屏时也保留接收上下文（需要找到其内部开关，或改 smali）。
   在拿到这条之前，任何"看门狗重建"方案都要先解决"重建路径为什么没跑完"。

**调试注意**：`ps | grep ui-lifecycle` 查不到它（进程名是 `sh`）；
`[ -d /proc/$(cat supervisor.pid) ]` 在 pid 文件为空时会因为 `-d /proc/` 为真而**假阳性**，
必须先判空。

**补充线索（尚未证实）**：`receive-session.sh ready)` 的 bounce 是 `setprop 0` → `sleep 4` → `setprop 1`，
而 mosey 只在**上下文创建那一刻**读一次该属性。provider 若在这 4 秒窗口内启动，读到 0 就不会广播。
`[port-B]` 加这 4 秒是为了绕开 provider 自己的 15 秒重试门，但顺带把"置位时机"与"启动时机"耦合了。
这条能解释"轻量重建为什么失败"，但**不能**解释"亮屏不自愈"（后者已由 ui-session 标记永不失效解释）。
重做实验时要单独验证它，不要与标记问题混在一起。


### P1 — 吞吐上限

TX 瓶颈已归因收档（七点八）：固件 mgmt-tx 串行 ≈200 命令/s，调参全部顶格。
出路是七点九的 Step 3（数据面搬迁 + 我方 TX BA），作为独立里程碑推进，
不在主力设备上边用边改。

### P1 — `opairshare_target_fault` 阻塞拆除

一旦置位，会话无法在不重启的情况下释放。需要在 fault 路径上加一个"强制复位"入口。

### P2 — `_airdrop._tcp` TXT 仍简陋

本机广播 `{flags=489}`，Apple 设备广播 `_dc=2` 加更丰富标志位。未观察到影响发现，但未在较新 iOS 上验证。

### P2 — 跨信道共存

当前共存成立的前提是 AP 与 AWDL 同在 5745（SCC）。本机无 DBS/SBS（`dbs=0 sbs=0`），AP 换信道时
STA 必须跟随，会话只能拆除重建。可探索的方向是在 `policy_mgr` 里让 PAS 跟随 STA 频点（而不是固定 149），
但这会与上游"固定 149"的假设冲突，改动面较大。

### P2 — 没有自动化测试

目前全靠真机手动验证。可以把 `status-snapshot.sh` 的输出做基线快照对比，
在 CI 里对脚本做 `sh -n` 语法检查，对 `SHA256SUMS`/`APP-CALLBACK-SHA256SUMS` 做一致性检查。
