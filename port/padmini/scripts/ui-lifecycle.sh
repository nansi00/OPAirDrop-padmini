#!/system/bin/sh
# Keep the driver/native server resident; share provider ownership between UI
# and continuous module-owned background reception.
set -eu
MODDIR=$(CDPATH= cd -- "${0%/*}/.." && pwd)
. "$MODDIR/bin/common.sh"
. "$MODDIR/bin/receive-startup.sh"
. "$MODDIR/bin/coex-wifi.sh"
. "$MODDIR/bin/kernel-identity.sh"
. "$MODDIR/bin/share-mode.sh"
init_state
exec 8> "$STATE/provider.flock"
flock -n 8 8>&8 || exit 0
echo "$$" > "$STATE/supervisor.pid"
cleanup() {
    receive_warmup_cleanup
    /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&- || echo 'Cannot clear AirDrop receive readiness' >&2
    [ "$(cat "$STATE/supervisor.pid" 2>/dev/null || true)" != "$$" ] || rm -f "$STATE/supervisor.pid"
    [ "$(cat "$STATE/supervisor-ready" 2>/dev/null || true)" != "$(boot_id) $$" ] || rm -f "$STATE/supervisor-ready"
    rm -f "$STATE/foreground-$$.txt"
    exec 8>&-
}
trap cleanup EXIT
trap 'exit 0' INT TERM

# A prior supervisor may have died before its EXIT trap. Never inherit its
# admission gate before validating this boot's coex/provider ownership.
/system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-

/system/bin/sh "$MODDIR/bin/speed-history.sh" start 8>&-

wifi_session() {
    CLASSPATH="$MODDIR/payload/native/session-wifi.jar" \
        /system/bin/timeout -k 2 18 /system/bin/app_process /system/bin OPAirShareSessionWifi "$1" "$STATE/session-wifi" 8>&-
}

# [port-W] OPPO's own share-visibility switch drives AirDrop. Measured mapping
# of settings/system/oshare_state: 1 = 所有人 (everyone, the 10-minute mode),
# 2 = 仅限联系人 (contacts), 0 = 接收关闭 (off). oshare_active_state follows it
# (1/0) and oshare_permission_state stays 1, so state is the one to read.
oshare_everyone() {
    [ "$(/system/bin/settings get system oshare_state 2>/dev/null)" = 1 ]
}

foreground_state() {
    SHARE_MODE=$(active_share_mode)
    activities_file="$STATE/foreground-$$.txt"
    if ! /system/bin/timeout 4 /system/bin/dumpsys activity activities > "$activities_file" 2>/dev/null; then
        echo unknown;return
    fi
    resumed=$(grep -E 'topResumedActivity=|mResumedActivity:|ResumedActivity:' "$activities_file" || true)
    if [ -z "$resumed" ];then echo unknown;return;fi
    if { [ "$SHARE_MODE" != oshare ] && printf '%s\n' "$resumed" | grep -Eq 'com\.google\.android\.gms/[^ ]*nearby\.sharing\.'; } ||
       { [ "$SHARE_MODE" != quickshare ] && printf '%s\n' "$resumed" | grep -Eq '(com\.coloros\.oshare/(\.ui\.ShareActivity|com\.(oplus|coloros)\.oshare\.ui\.(IOSShare|Share|ShareShortcut|SecurityCheck)Activity)|com\.android\.intentresolver/(\.ChooserActivity(Launcher)?|com\.android\.intentresolver\.ChooserActivity(Launcher)?))([ }]|$)'; }; then
        echo open;return
    fi
    if [ "$SHARE_MODE" != oshare ] && [ -e "$STATE/ui-session" ] &&
       printf '%s\n' "$resumed" | grep -Eq '(com\.android\.documentsui|com\.google\.android\.documentsui)/';then
        task=$(printf '%s\n' "$resumed" | sed -n 's/.* t\([0-9][0-9]*\).*/\1/p' | head -n 1)
        if [ -n "$task" ] &&
           grep -Eq "com\.google\.android\.gms/[^ ]*nearby\.sharing\..* t${task}[ }]" "$activities_file";then
            echo open;return
        fi
    fi
    echo closed
}

# [port-B] The platform provider drops the STA association while the PAS vdev
# is armed. Once the radio is ours again the framework has to rejoin by itself;
# bounce the toggle only when it does not, so a finished AirDrop session never
# leaves the device offline.
sta_resume_wait() {
    [ "$(cat "$STATE/wifi-before" 2>/dev/null || echo 1)" = 1 ] || return 0
    sta_n=0
    while [ "$sta_n" -lt 20 ];do
        if coex_wifi_read && ! pas_session_armed;then return 0;fi
        sleep 1;sta_n=$((sta_n+1))
    done
    echo 'STA did not return after the session; restarting Wi-Fi'
    wifi_restore 0 || return 8
    sleep 1
    wifi_restore 1 || return 8
    sta_n=0
    while [ "$sta_n" -lt 30 ];do
        if coex_wifi_read && ! pas_session_armed;then return 0;fi
        sleep 1;sta_n=$((sta_n+1))
    done
    echo 'STA still down after the session; association must be restored manually'
    return 0
}

close_session() {
    /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&- || return 8
    # Inspect App transfer state before releasing the original provider.
    /system/bin/sh "$MODDIR/bin/transfer-idle.sh" 8>&- || return 9
    if [ "${1:-normal}" != recover ];then
        [ "$(foreground_state)" = closed ] || return 10
        if [ "$(/system/bin/sh "$MODDIR/bin/receive-session.sh" wanted 8>&-)" = 1 ];then return 10;fi
    fi
    /system/bin/timeout -k 2 35 /system/bin/sh "$MODDIR/bin/provider.sh" release 8>&- || return 6
    [ -z "$(pidof "$PKG" || true)" ] || return 6
    reply=$(framework timeout 15 service call "$SERVICE" 2 i32 1 i32 4) || return 6
    printf '%s\n' "$reply" > "$STATE/ui-native-stop.txt"
    echo "$reply" | grep -q fffffff && return 6
    P=/sys/module/qca_cld3_wcn7750/parameters
    [ "$(cat "$P/opairshare_bridge_pending")" = 0 ] || return 7
    grep -q 'busy=0 fault=0 error=0 accepting=0 vdev=255 freq=0' "$P/opairshare_channel_state" || return 7
    grep -q 'used=0 armed=0 pending=0 active=0 fault=0' "$P/opairshare_awdl_rx_mac_filter" || return 7
    if [ -e "$STATE/session-wifi" ]; then wifi_session restore || return 8; fi
    /system/bin/sh "$MODDIR/bin/coex-session.sh" restore 8>&- || return 8
    sta_resume_wait || return 8
    /system/bin/sh "$MODDIR/bin/receive-session.sh" release-host 8>&- || return 8
    rm -f "$STATE/ui-session"
    echo 'UI_CLOSED_RADIO_RELEASED_DRIVER_RETAINED'
}

# Serialize connection changes with settings and sharing-mode transitions.
monitor_coex_wifi() {
    coex_recover=0
    exec 6> "$STATE/settings.flock"
    if ! flock -n 6 6>&6;then
        exec 6>&-
        return 1
    fi
    if coex_wifi_eligible;then
        if [ -e "$STATE/coex-wifi-blocked" ];then
            rm -f "$STATE/coex-wifi-blocked" || { exec 6>&-;return 1; }
            echo "COEX_WIFI_ELIGIBLE class=$coex_wifi_class frequency=${coex_wifi_frequency:-none}"
        fi
        # A class/scope/network change needs a fresh profile. A channel
        # change inside the same class is handled by the driver policy.
        if [ -d "$STATE/coex-session" ] &&
           { [ "$(cat "$STATE/coex-session/class" 2>/dev/null)" != "$coex_wifi_class" ] ||
             [ "$(cat "$STATE/coex-session/scope" 2>/dev/null)" != "$(coex_scope)" ] ||
             [ "$(cat "$STATE/coex-session/network" 2>/dev/null)" != "$coex_wifi_network" ]; };then
            if [ ! -e "$STATE/coex-session/invalidated" ];then
                touch "$STATE/coex-session/invalidated" || { exec 6>&-;return 1; }
                echo 'COEX_WIFI_CHANGED: rebuilding session when idle'
            fi
        fi
        # A foreground legacy session must stop before upgrading to coex.
        if [ -e "$STATE/ui-session" ] && [ ! -d "$STATE/coex-session" ];then coex_recover=1;fi
    else
        if [ "$(cat "$STATE/coex-wifi-blocked" 2>/dev/null)" != "$coex_wifi_reason" ];then
            printf '%s\n' "$coex_wifi_reason" > "$STATE/coex-wifi-blocked.tmp" &&
                mv "$STATE/coex-wifi-blocked.tmp" "$STATE/coex-wifi-blocked" || { exec 6>&-;return 1; }
            echo "COEX_WIFI_SUSPENDED reason=$coex_wifi_reason class=${coex_wifi_class:-unknown} frequency=${coex_wifi_frequency:-unknown}"
        fi
        [ ! -d "$STATE/coex-session" ] || touch "$STATE/coex-session/invalidated" || { exec 6>&-;return 1; }
    fi
    if [ -e "$STATE/coex-session/invalidated" ];then coex_recover=1;fi
    exec 6>&-
}

off_samples=0
provider_samples=0
provider_failures=0
provider_ready=0
receive_published=0
receive_samples=10
# [port-AA] consecutive close_session failures; see the close branch below
close_failures=0
# [port-O] rate limit for the Wi-Fi radio restore retry
wifi_keep_hold=0
# [port-M] rate limit for the autojoin re-assert (one app_process launch per hold)
autojoin_hold=0
while same_boot "$STATE/stack-boot" && [ ! -e "$STATE/disabled" ] &&
      [ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ]; do
    kernel_matches || { echo 'Driver identity changed; no automatic reload'; exit 6; }
    if ! same_boot "$STATE/server-boot" ||
       ! pid_is "$(cat "$STATE/server.pid" 2>/dev/null || true)" '/system_ext/bin/mosey_server'; then
        # [port-AB] Recover in place instead of exiting. Exiting here left the
        # module unable to re-arm after a hard Wi-Fi drop or a driver reload that
        # took mosey_server with it: nothing else restarts this loop until the next
        # boot, so Wi-Fi could come back and AirDrop would stay dead. control.sh
        # start takes the same-boot fast path, restarts the native server when it
        # is missing and re-activates the provider, which is exactly the recovery
        # needed. Exit only if that fails, so service.sh's counter still applies.
        echo 'Native server lost; attempting in-place recovery'
        if /system/bin/timeout 120 /system/bin/sh "$MODDIR/bin/control.sh" start \
             >> "$STATE/supervisor.log" 2>&1; then
            echo 'NATIVE_SERVER_RECOVERED'
            sleep 2
            continue
        fi
        echo 'Native server recovery failed; exiting so service.sh counts it'
        exit 6
    fi
    printf '%s %s\n' "$(boot_id)" "$$" > "$STATE/supervisor-ready"
    if ! apply_share_mode;then
        receive_published=0
        sleep 1;continue
    fi
    if ! monitor_coex_wifi;then
        /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
        receive_published=0
        sleep 1;continue
    fi
    /system/bin/sh "$MODDIR/bin/coex-session.sh" tick 8>&- || echo 'COEX_RX_RETRY: retaining session'
    # [port-O] The module switches the radio off during the driver swap. If the
    # restore does not take, the user is left with no Wi-Fi and no way back: a
    # scan while PAS is armed is rejected outright (wlan_hdd_scan.c:539
    # "Passthru mode active - rejecting scan req"), so Settings shows no
    # networks at all and nothing can be joined by hand. Re-enable the radio
    # when the saved startup state says Wi-Fi should be on.
    if [ "$wifi_keep_hold" -gt 0 ];then wifi_keep_hold=$((wifi_keep_hold-1));fi
    if [ "$wifi_keep_hold" = 0 ] && [ ! -e "$STATE/startup-incomplete" ] &&
       [ "$(cat "$STATE/wifi-before" 2>/dev/null || echo 0)" = 1 ] &&
       [ "$(wifi_state 2>/dev/null || echo 1)" = 0 ];then
        # [port-AC] Tell a switched-off radio apart from a wedged framework.
        # With global wifi_on already 1 but the framework still reporting disabled,
        # svc wifi enable cannot help: the vendor HAL failed to start
        # (logcat: 'WifiVendorHal: Failed to start vendor HAL', followed by
        # WifiSelfRecovery). Retrying every hold only adds noise and load, and this
        # log reached 53 calls in one day of session churn. Log the diagnosis once
        # per long hold and leave the recovery to a reboot.
        if [ "$(settings get global wifi_on 2>/dev/null)" = 1 ]; then
            echo 'WIFI_HAL_WEDGED: wifi_on=1 but framework reports disabled; reboot required'
            wifi_keep_hold=60
        else
            echo 'WIFI_RADIO_OFF_RESTORING'
            framework timeout 8 svc wifi enable >/dev/null 2>&1 || true
            wifi_keep_hold=20
        fi
    fi
    # [port-M] mosey turns the framework's global autojoin off when its provider
    # starts, and an LSPosed module scoped to mosey causes a second call that
    # never goes through mosey's patched byt.q(Z). Once off, the framework stops
    # picking networks: a session rebuild drops the STA and nothing re-associates
    # it, so Wi-Fi looks dead until the user taps the network. Re-assert the flag
    # periodically; it is a single binder call and idempotent, so the cost is one
    # app_process launch every autojoin_hold ticks.
    if [ "$autojoin_hold" -gt 0 ];then autojoin_hold=$((autojoin_hold-1));fi
    if [ "$autojoin_hold" = 0 ];then
        if ! /system/bin/sh "$MODDIR/bin/autojoin.sh" ensure 8>&-;then
            echo 'AUTOJOIN_KEEP_FAILED: continuing'
        fi
        autojoin_hold=30
    fi
    if [ "$coex_recover" = 1 ];then
        # Close admission immediately, including while the share UI is open.
        # Busy/unknown transfers retain the provider, RX host and snapshots.
        /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
        receive_published=0
        # [port-E] A faulted PAS vdev returns 7 until it settles. Retry a few
        # times instead of killing the supervisor outright: exiting here left the
        # radio owned by a dead session and forced a reboot to recover.
        rc=0
        close_session recover || rc=$?
        recover_tries=0
        while [ "$rc" = 7 ] && [ "$recover_tries" -lt 3 ];do
            sleep 2;recover_tries=$((recover_tries+1));rc=0
            close_session recover || rc=$?
        done
        case "$rc" in
            0)
                provider_failures=0;provider_ready=0;provider_samples=0;receive_samples=10
                echo 'COEX_WIFI_SESSION_RELEASED';;
            9) ;;
            *)
                echo "Wi-Fi recovery uncertain rc=$rc; session retained"
                if [ "$recover_tries" -ge 3 ];then
                    echo 'Session did not settle after retries; releasing the stack for manual recovery'
                    touch "$STATE/disabled"
                fi
                exit "$rc";;
        esac
        sleep 1;continue
    fi
    # Only current Mosey sockets on mosey0; leave global TCP settings alone.
    socket_owner=$(pidof "$PKG" || true)
    case "$socket_owner" in
        ''|*[!0-9]*) ;;
        *)
            if /system/bin/timeout -k 1 2 "$MODDIR/payload/native/opairshare-socket-buffer" "$socket_owner" --apply 8>&-; then
                socket_guard_failed=0
            elif [ "${socket_guard_failed:-0}" = 0 ]; then
                echo 'Mosey socket-buffer guard unavailable; session retained'
                socket_guard_failed=1
            fi
            ;;
    esac
    receive_requested=$(/system/bin/sh "$MODDIR/bin/receive-session.sh" wanted 8>&-)
    receive_eligible=0
    receive_samples=$((receive_samples+1))
    if [ "$receive_requested" = 1 ];then receive_eligible=1;fi
    if [ "$receive_eligible" != 1 ] && [ "$receive_published" = 1 ];then
        /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
        receive_published=0
    fi
    foreground=$(foreground_state)
    if [ "$foreground" = unknown ] && [ "$receive_eligible" != 1 ];then
        off_samples=0;echo 'Cannot read foreground UI; retain current session';sleep 2;continue
    fi
    # [port-V] On-demand PAS. Measured on this device: with the PAS/wondertap
    # vdev alive the STA gets 10 Mbps, and with the vdev absent it gets 284 Mbps
    # -- the coexistence interface costs 28x, while pausing the monitor
    # subscription alone bought only 65%. $STATE/ondemand-pas turns "receive"
    # from a trigger into a permission: the session is prepared only while the
    # share UI is open, so idle Wi-Fi runs at full speed and the device becomes
    # discoverable when the user asks for it (the same rule iOS applies to
    # itself). Without the marker the old resident behaviour is unchanged.
    # Prepare the coexistence session when any of these holds:
    #   - the share UI is open (any visibility);
    #   - on-demand mode is off and the user wants receive (old resident behaviour);
    #   - on-demand mode is on and OPPO's visibility is 所有人, so the tablet stays
    #     discoverable in the background and the peer can push to it.
    # Leaving 所有人, or choosing 仅限联系人 / 接收关闭, releases the session and
    # returns full Wi-Fi speed.
    if [ "$foreground" = open ] ||
       { [ "$receive_eligible" = 1 ] && [ ! -e "$STATE/ondemand-pas" ]; } ||
       { [ -e "$STATE/ondemand-pas" ] && oshare_everyone; }; then
        off_samples=0
        if [ ! -e "$STATE/ui-session" ]; then
            # Requested coexistence never mutates association/autojoin. When
            # the current association cannot be served (disconnected, Wi-Fi
            # disabled or a strict-scope mismatch), keep the share UI without a
            # module-owned session and wait for a supported state.
            if coex_requested && [ -e "$STATE/coex-wifi-blocked" ];then
                sleep 1;continue
            fi
            # A stale same-boot snapshot belongs to an interrupted session.
            [ ! -e "$STATE/session-wifi" ] || { echo 'Unrestored UI session; stop required'; exit 8; }
            exec 6> "$STATE/settings.flock"
            if ! flock -n 6 6>&6;then exec 6>&-;sleep 1;continue;fi
            # A transient prepare failure retries; the user's preference stays.
            if ! OPAIRSHARE_SETTINGS_LOCK_HELD=1 /system/bin/sh "$MODDIR/bin/coex-session.sh" prepare 8>&- 6>&6; then
                /system/bin/sh "$MODDIR/bin/coex-session.sh" restore 8>&- || exit 8
                exec 6>&-
                sleep 3
                continue
            fi
            [ -d "$STATE/coex-session" ] || { exec 6>&-;sleep 1;continue; }
            boot_id > "$STATE/ui-session"
            startup_trace COEX_READY
            exec 6>&-
            receive_warmup_start
            startup_trace PROVIDER_START_BEGIN
            if ! /system/bin/timeout -k 2 35 /system/bin/sh "$MODDIR/bin/provider.sh" ensure 8>&-; then
                provider_ready=0
                provider_failures=1
                echo 'Provider activation failed; retain ownership for session cleanup'
            else
                provider_ready=1
                echo 'UI_OR_RECEIVE_ORIGINAL_PROVIDER_READY'
            fi
            startup_trace PROVIDER_START_DONE
            receive_warmup_wait
            provider_samples=0
        else
            provider_samples=$((provider_samples+1))
            if [ -z "$(pidof "$PKG" || true)" ];then
                provider_ready=0
                /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
                receive_published=0
                provider_samples=10
            fi
            if [ "$provider_samples" -ge 10 ] && [ "$provider_failures" -lt 3 ]; then
                if /system/bin/timeout -k 2 35 /system/bin/sh "$MODDIR/bin/provider.sh" ensure 8>&-;then
                    provider_failures=0;provider_ready=1
                else
                    provider_ready=0
                    /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
                    receive_published=0
                    provider_failures=$((provider_failures+1));echo "Provider retry failed count=$provider_failures"
                fi
                provider_samples=0
            fi
        fi
        if [ "$receive_eligible" = 1 ] && [ "$provider_ready" = 1 ] && [ "$receive_samples" -ge 10 ];then
            if /system/bin/sh "$MODDIR/bin/receive-session.sh" ensure-ui 8>&-;then
                [ "$receive_published" = 1 ] || startup_trace RECEIVE_HOST_READY
                # Recheck module/coexistence ownership before opening admission.
                receive_previous=$receive_published
                receive_published=$(/system/bin/sh "$MODDIR/bin/receive-session.sh" ready 8>&-)
                if [ "$receive_previous" != 1 ] && [ "$receive_published" = 1 ];then startup_trace RECEIVE_GATE_OPEN;fi
            else
                /system/bin/sh "$MODDIR/bin/receive-session.sh" clear 8>&-
                receive_published=0
                echo 'OShare receiver UI unavailable; AirDrop receive admission closed'
            fi
            receive_samples=0
        fi
    else
        off_samples=$((off_samples+1))
        if [ "$off_samples" -ge 3 ] && [ -e "$STATE/ui-session" ]; then
            if close_session; then
                provider_failures=0;provider_ready=0;receive_published=0;close_failures=0
            else
                rc=$?
                if [ "$rc" = 10 ];then off_samples=0
                elif [ "$rc" = 9 ]; then :
                else
                    # [port-AA] A failed close must not kill the session manager.
                    # Exiting here left AirDrop impossible to re-arm and OPPO's
                    # share UI unopenable until a reboot, because service.sh only
                    # starts this script at boot -- that is the "had to reboot
                    # after closing the sheet" symptom. Retry instead, and after
                    # three consecutive failures force the share app out of the
                    # way (it is the usual blocker for close_session's pidof gate)
                    # before one recover-mode attempt.
                    close_failures=$((close_failures+1))
                    echo "UI close uncertain rc=$rc; attempt $close_failures; keeping supervisor alive"
                    if [ "$close_failures" -ge 3 ]; then
                        framework timeout 10 am force-stop "$PKG" || true
                        if close_session recover; then
                            provider_failures=0;provider_ready=0;receive_published=0
                            echo 'UI_CLOSE_RECOVERED'
                        else
                            echo "UI_CLOSE_RECOVER_FAILED rc=$?; session left as-is"
                        fi
                        close_failures=0
                    fi
                    off_samples=0
                fi
            fi
        fi
    fi
    sleep 1
done
