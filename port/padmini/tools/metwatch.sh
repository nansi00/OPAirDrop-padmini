#!/system/bin/sh
# Passive sampler for the AWDL TX path.
#
# Records opairshare_tx_metrics together with opairshare_agg_stats every 30 s, so
# a later analysis can split samples into "transfer in progress" (agg bytes grew)
# and "idle" and read the wmi_prepare histogram only from the busy ones. Read-only:
# it never writes a driver parameter.
#
# Log is bounded: when it grows past ~4000 lines the oldest half is dropped.
P=/sys/module/qca_cld3_wcn7750/parameters
L=/data/local/tmp/metwatch.log
while true; do
    if [ -r "$P/opairshare_tx_metrics" ] && [ -r "$P/opairshare_agg_stats" ]; then
        {
            printf '=== %s agg=%s\n' \
                "$(date '+%m-%d %H:%M:%S')" \
                "$(cat "$P/opairshare_agg_stats" | tr -d ' \n')"
            cat "$P/opairshare_tx_metrics"
        } >> "$L" 2>/dev/null
    fi
    n=$(wc -l < "$L" 2>/dev/null || echo 0)
    if [ "$n" -gt 4000 ]; then
        tail -n 2000 "$L" > "$L.tmp" 2>/dev/null && mv -f "$L.tmp" "$L"
    fi
    sleep 30
done
