#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/bin/common.sh"
init_state
rm -f "$STATE/coex-off" "$STATE/coex-same149-only"
: > "$STATE/startup-trace.log"
startup_trace BOOT_SERVICE_ENTER
i=0
while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$i" -lt 90 ];do sleep 2;i=$((i+1));done
[ "$(getprop sys.boot_completed)" = 1 ] || exit 2
startup_trace ANDROID_READY
. "$MODDIR/bin/share-mode.sh"
init_share_mode || exit 3
# Complete a recovery-mode install or an LSPosed configuration deferred at install.
if [ -f "$STATE/oshare-setup-pending" ]; then
    /system/bin/sh "$MODDIR/bin/install-oshare.sh" "$MODDIR" boot >> "$STATE/oshare-install.log" 2>&1 || true
fi
# Installer enables one boot attempt.
[ -e "$STATE/autostart" ] && [ ! -e "$STATE/disabled" ] || exit 0

# [port-X] An unfinished startup is retried, not punished. control.sh writes
# startup-incomplete at the very start of the swap, so an ordinary reboot, a
# power loss or a killed script leaves the marker behind. The old code answered
# that with 'touch disabled', and the module then stayed off until someone
# deleted the marker by hand -- observed twice on this device. A marker with the
# stock driver still loaded means the swap never happened, so retrying is safe;
# with our driver loaded the stack is half swapped, so put it back first.
if [ -e "$STATE/startup-incomplete" ]; then
    if grep -q '^qca_cld3_wcn7750 13520896 ' /proc/modules; then
        echo 'PRIOR_STARTUP_INCOMPLETE: stock stack loaded, retrying'
    else
        echo 'PRIOR_STARTUP_INCOMPLETE: our stack present, restoring before retry'
        /system/bin/timeout 60 /system/bin/sh "$MODDIR/bin/control.sh" stop >/dev/null 2>&1 || true
    fi
    rm -f "$STATE/startup-incomplete"
    startup_trace PRIOR_STARTUP_RETRIED
fi

failures=$(cat "$STATE/start-failures" 2>/dev/null || echo 0)
case "$failures" in ''|*[!0-9]*) failures=0;; esac
if /system/bin/sh -x "$MODDIR/bin/control.sh" start > "$STATE/boot-start.log" 2>&1;then
    rm -f "$STATE/start-failures"
    log -t opairshare-quickshare 'r24 resident driver, transfer callbacks and UI lifecycle ready'
else
    failures=$((failures+1))
    echo "$failures" > "$STATE/start-failures"
    # [port-X] One bad boot is a bad boot; two in a row is a real fault. Give the
    # module one automatic retry instead of disabling it on the first miss.
    if [ "$failures" -ge 2 ]; then
        touch "$STATE/disabled"
        log -t opairshare-quickshare "r24 startup failed ${failures} times; disabled until inspected"
    else
        log -t opairshare-quickshare "r24 startup failed (attempt ${failures}); retrying next boot"
    fi
fi
