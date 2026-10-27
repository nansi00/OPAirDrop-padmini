#!/system/bin/sh
# Throughput bench for the AWDL/PAS data path (arm-and-wait edition).
#
# Fixes over the previous version:
#  - arms only after THRESH bytes of cumulative growth; AWDL keepalive frames
#    move ~780 bytes and used to trip the arm immediately
#  - uses the correct parameter name opairshare_awdl_flow_state (not
#    opairshare_flow_state), whose failure made the script exit non-zero
#  - samples pending/native_live during the transfer so we can tell whether
#    passthru_awdl_capacity is actually being reached
#
# Usage: bench.sh [arm_timeout_s] [threshold_bytes]
S=/sys/module/qca_cld3_wcn7750/parameters
ARM=${1:-900}
THRESH=${2:-200000}

read_bytes() { cat "$S/opairshare_agg_stats" 2>/dev/null | sed -n 's/.*bytes=\([0-9]*\).*/\1/p'; }
# NOTE: sed with a leading .* is greedy and matched peak_native_live= instead of
# the live counter, which silently reported the peak as the current value.
read_live()  { cat "$S/opairshare_tx_metrics" 2>/dev/null | tr ' ' '\n' | sed -n 's/^native_live=\([0-9]*\)$/\1/p'; }
read_pend()  { cat "$S/opairshare_awdl_flow_state" 2>/dev/null | sed -n 's/.*pending=\([0-9]*\).*/\1/p'; }

b0=$(read_bytes)
[ -n "$b0" ] || { echo "agg_stats unavailable; driver not our build?"; exit 2; }

echo "cfg: tid=$(cat $S/passthru_awdl_tid) cap=$(cat $S/passthru_awdl_capacity) low=$(cat $S/passthru_awdl_lowmark) ack=$(cat $S/passthru_awdl_ack_policy) phy=$(cat $S/passthru_awdl_phy) mcs=$(cat $S/passthru_awdl_mcs) nss=$(cat $S/passthru_awdl_nss)"
echo "baseline bytes=$b0 threshold=$THRESH"
echo "ARMED: 等待传输开始（最多 ${ARM}s，累计增长超过 ${THRESH} 字节才计时）"

wait_s=0
while [ "$wait_s" -lt "$ARM" ]; do
    sleep 2
    wait_s=$((wait_s + 2))
    now=$(read_bytes)
    [ -n "$now" ] || continue
    if [ $((now - b0)) -ge "$THRESH" ]; then
        echo "START t_arm=${wait_s}s already_moved=$((now - b0))"
        break
    fi
done

if [ $((now - b0)) -lt "$THRESH" ]; then
    echo "NO_TRAFFIC within ${ARM}s (moved=$((now - b0))); nothing measured"
    exit 3
fi

prev=$(read_bytes)
total=0; peak=0; sum=0; active=0; idle=0; i=0; maxlive=0; maxpend=0
while [ "$idle" -lt 20 ] && [ "$i" -lt 240 ]; do
    sleep 2
    i=$((i + 2))
    now=$(read_bytes); live=$(read_live); pend=$(read_pend)
    [ -n "$now" ] || continue
    [ -n "$live" ] && [ "$live" -gt "$maxlive" ] && maxlive=$live
    [ -n "$pend" ] && [ "$pend" -gt "$maxpend" ] && maxpend=$pend
    d=$((now - prev)); prev=$now; total=$((total + d))
    if [ "$d" -gt 1000 ]; then
        idle=0
        kbps=$((d / 2 / 1024))
        [ "$kbps" -gt "$peak" ] && peak=$kbps
        sum=$((sum + kbps)); active=$((active + 1))
        printf 't=%03ds %6d KB/s  live=%s pending=%s\n' "$i" "$kbps" "${live:-?}" "${pend:-?}"
    else
        idle=$((idle + 2))
    fi
done

echo "---"
echo "transfer_bytes=$total peak=${peak} KB/s avg_active=$(( active > 0 ? sum / active : 0 )) KB/s samples=${active} window=${i}s max_live=${maxlive} max_pending=${maxpend}"
cat "$S/opairshare_agg_stats"
cat "$S/opairshare_tx_pack_stats" 2>/dev/null
cat "$S/opairshare_tx_metrics" 2>/dev/null | tr ' ' '\n' | grep -E "^(peak_)?native_live=|^peak_queued=" | tr '\n' ' '
cat "$S/opairshare_ba_stats" 2>/dev/null
cat "$S/opairshare_awdl_flow_state" 2>/dev/null
exit 0
