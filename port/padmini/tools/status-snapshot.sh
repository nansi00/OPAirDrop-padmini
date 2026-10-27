#!/system/bin/sh
# 一次调用打印完整状态快照，供开发时定位问题。
# 用法： su -c 'sh /data/local/tmp/status-snapshot.sh'
#   或  adb shell 'su -c "sh /data/local/tmp/status-snapshot.sh"'
STATE=/data/adb/opairshare
MODDIR=/data/adb/modules/opairshare
P=/sys/module/qca_cld3_wcn7750/parameters
PKG=com.google.android.mosey
COMP=$PKG/.ExternalSharingService

echo "===== 环境 ====="
echo "model=$(getprop ro.product.model) sdk=$(getprop ro.build.version.sdk)"
echo "kernel=$(uname -r)"
echo "module=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)"
echo "boot=$(cat "$STATE/../opairshare/boot" 2>/dev/null || true)"

echo
echo "===== 标志位（出现即异常） ====="
for f in disabled restoring startup-incomplete coex-session.stale; do
    [ -e "$STATE/$f" ] && echo "  PRESENT  $f"
done
echo "  autostart=$([ -e "$STATE/autostart" ] && echo yes || echo no)"
echo "  flags 检查结束"

echo
echo "===== supervisor ====="
pid=$(cat "$STATE/supervisor.pid" 2>/dev/null || true)
echo "  supervisor.pid=${pid:-none}"
if [ -n "${pid:-}" ] && [ -r "/proc/$pid/cmdline" ]; then
    echo "  cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline")"
else
    echo "  cmdline=<进程不存在>"
fi
echo "  supervisor-ready=$(cat "$STATE/supervisor-ready" 2>/dev/null || echo none)"

echo
echo "===== mosey ====="
echo "  disabled=$(pm list packages -d 2>/dev/null | grep -c "$PKG")  (0 = 正常)"
echo "  provider_pid=$(pidof "$PKG" 2>/dev/null || echo none)"
records=$(timeout 8 dumpsys activity service "$COMP" 2>/dev/null || true)
printf '%s\n' "$records" | grep -E 'mDNS advertising|BLE scanning|OPAIRSHARE_RECEIVE busy|OPAIRSHARE_DISCOVERY|OPAIRSHARE_MODE' | sed 's/^/  /'
printf '%s\n' "$records" | grep -oE 'Active Transfers \([0-9]+\)' | sed 's/^/  /'
printf '%s\n' "$records" | grep -c 'isTransferFinished=false' | sed 's/^/  未完成传输数=/'

echo
echo "===== 驱动 PAS ====="
if [ -r "$P/opairshare_channel_state" ]; then
    echo "  channel_state : $(cat "$P/opairshare_channel_state")"
    echo "  target_state  : $(cat "$P/opairshare_awdl_target_state" | tr '\n' ' ')"
    echo "  ba_stats      : $(cat "$P/opairshare_ba_stats")"
    echo "  agg_stats     : $(cat "$P/opairshare_agg_stats")"
    echo "  flow_state    : $(cat "$P/opairshare_awdl_flow_state")"
    echo "  native_rx     : $(cat "$P/opairshare_native_rx_stats")"
    echo "  coexist       : sta_coexist=$(cat "$P/passthru_sta_coexist") concurrent=$(cat "$P/passthru_awdl_allow_concurrent") backpressure=$(cat "$P/passthru_awdl_backpressure")"
else
    echo "  参数不存在：驱动不是本移植版，或模块未加载"
fi

echo
echo "===== Wi-Fi ====="
echo "  ip=$(ip -4 addr show wlan0 2>/dev/null | grep -o 'inet [0-9.]*' || echo none)"
timeout 8 dumpsys wifi 2>/dev/null | grep -m1 'mWifiInfo SSID' \
    | sed -E 's/.*SSID: ([^,]*), BSSID: ([^,]*).*state: ([A-Z_]*).*Frequency: ([0-9-]*)MHz.*/  ssid=\1 bssid=\2 state=\3 freq=\4MHz/'
echo "  wonder0=$(iw dev wonder0 info 2>/dev/null | sed -n 's/.*channel \([0-9]*\) (\([0-9]*\) MHz).*/\1 (\2 MHz)/p' || echo none)"

echo
echo "===== 附近设备（_dc 判定可见性）====="
SELF_DIR=${0%/*}
if [ -f "$SELF_DIR/nearby.sh" ]; then
    /system/bin/sh "$SELF_DIR/nearby.sh"
else
    echo "  nearby.sh 不在同目录，跳过"
fi
