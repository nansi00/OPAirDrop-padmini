#!/system/bin/sh
# One-shot readiness report for the OPAirDrop module.
# Kept as a file so nested quoting in adb shell invocations cannot corrupt it.
M=/data/adb/modules/opairshare
S=/data/adb/opairshare
P=/sys/module/qca_cld3_wcn7750/parameters

echo "version      : $(sed -n 's/^version=//p' $M/module.prop 2>/dev/null)"
echo "disabled     : $([ -e $M/disable ] && echo YES || echo no)"
echo "flags        : $(ls $S 2>/dev/null | grep -E '^disabled$|^restoring$|^startup-incomplete$' | tr '\n' ' ')"
echo "driver_params: $([ -r $P/passthru_awdl_collect_us ] && echo loaded || echo MISSING)"
echo "collect_us   : $(cat $P/passthru_awdl_collect_us 2>/dev/null)"
echo "channel      : $(cat $P/opairshare_channel_state 2>/dev/null)"
echo "mosey_server : $(pidof mosey_server 2>/dev/null || echo absent)"
echo "supervisor   : $([ -f $S/supervisor.pid ] && [ -d /proc/$(cat $S/supervisor.pid 2>/dev/null) ] && echo alive || echo dead)"
echo "mosey_proc   : $(pidof com.google.android.mosey 2>/dev/null || echo absent)"
echo "net          : $(ping -c 1 -W 1 192.168.0.1 >/dev/null 2>&1 && echo ok || echo fail)"
echo "share_mode   : $(getprop debug.opairshare.share_mode)"
