#!/system/bin/sh
# Watch for AWDL receive activity.
#
# Asymmetric discovery ("iPhone sees the pad, the pad does not see the iPhone")
# can be either the peer not transmitting or our RX path being dead. This tells
# them apart: it waits until opairshare_native_raw_seen moves, so the caller only
# has to keep the peer's AirDrop sheet open, no timing coordination needed.
#
# Usage: rx-probe.sh [timeout_s]   (default 120)
S=/sys/module/qca_cld3_wcn7750/parameters
TMO=${1:-120}

seen()   { cat "$S/opairshare_native_raw_seen" 2>/dev/null; }
amit()   { cat "$S/opairshare_native_raw_admitted" 2>/dev/null; }
deliv()  { cat "$S/opairshare_native_raw_delivered" 2>/dev/null; }

a0=$(seen)
[ -n "$a0" ] || { echo "raw_seen unavailable"; exit 2; }
echo "raw_seen=$a0  等待对端 AWDL 帧（最多 ${TMO}s）"

i=0
while [ "$i" -lt "$TMO" ]; do
    sleep 5
    i=$((i + 5))
    a=$(seen)
    d=$((a - a0))
    printf 't=%03ds  Δraw=%d  admitted=%s delivered=%s\n' "$i" "$d" "$(amit)" "$(deliv)"
    if [ "$d" -gt 0 ]; then
        echo "RESULT: RX_ALIVE (收到 $d 帧)"
        cat "$S/opairshare_awdl_target_state"
        cat "$S/opairshare_awdl_rx_mac_filter" 2>/dev/null
        exit 0
    fi
done

echo "RESULT: RX_SILENT —— 整个窗口一个 AWDL 原始帧都没收到"
cat "$S/opairshare_channel_state"
cat "$S/opairshare_awdl_target_state"
cat "$S/opairshare_native_rx_stats"
cat "$S/opairshare_awdl_rx_mac_filter" 2>/dev/null
exit 3
