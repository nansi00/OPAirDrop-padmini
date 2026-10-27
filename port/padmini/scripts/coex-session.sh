#!/system/bin/sh
# Own a UI/background coexistence session; never change Wi-Fi association.
set -eu
MODDIR=$(CDPATH= cd -- "${0%/*}/.." && pwd)
. "$MODDIR/bin/common.sh"
. "$MODDIR/bin/coex-wifi.sh"
init_state
P=/sys/module/qca_cld3_wcn7750/parameters
S="$STATE/coex-session"
knobs='passthru_sta_coexist passthru_awdl_allow_concurrent passthru_mgmt_home_channel passthru_awdl_amsdu passthru_awdl_phy passthru_awdl_mcs passthru_awdl_nss passthru_awdl_collect_us'
idle() {
    [ "$(cat "$P/opairshare_bridge_pending")" = 0 ] &&
    grep -q 'accepting=0 vdev=255 freq=0' "$P/opairshare_channel_state" &&
    grep -q '^used=0 armed=0 pending=0 active=0 fault=0' "$P/opairshare_awdl_rx_mac_filter"
}
# Every band inherits the selected TX profile, exactly as same149.
# Each session retains the user-selected performance profile.
# Rotated snapshots are kept only for inspection. Band switches rotate often,
# so bound the state directory instead of growing it for the device lifetime.
state_prune() {
    ls -1dt "$STATE"/coex-session.restored-* "$STATE"/coex-session.stale-* \
        "$STATE"/coex-session.incomplete-* 2>/dev/null | tail -n +9 |
        while IFS= read -r state_old; do rm -rf "$state_old" || true; done
    return 0
}
case "${1:-status}" in
    prepare)
        if [ "${OPAIRSHARE_SETTINGS_LOCK_HELD:-}" != 1 ];then
            exec 6> "$STATE/settings.flock"
            flock -n 6 6>&6 || { echo 'SETTINGS_BUSY retry next UI sample';exit 8; }
        fi
        idle
        [ ! -e "$STATE/callback-off" ] || { echo 'COEX_BLOCKED callback patch disabled';exit 8; }
        [ -z "$(getprop debug.op13.discovery)" ] && [ -z "$(getprop debug.opairshare.standby)" ] || exit 8
        [ ! -e "$S" ] && [ ! -e "$S.preparing" ] || exit 8
        if ! coex_wifi_eligible;then
            echo "COEX_BLOCKED reason=$coex_wifi_reason class=${coex_wifi_class:-unknown} frequency=${coex_wifi_frequency:-unknown}"
            exit 8
        fi
        freq=$coex_wifi_frequency
        class=$coex_wifi_class
        scope=$(coex_scope)
        # [port-K] 3 = "same149 SCC, no DBS". The shipped header
        # wlan_policy_mgr_opairshare_sta_coexist.h only defines 0/1/2 and gates
        # on `mode == 1 || mode == 2` and, for a same-channel pair,
        # `mode == 2`. Mode 2 is described as "DBS plus same149 SCC" and this
        # platform has no DBS (OPAIRSHARECOEXHW dbs=0 sbs=0); measured both ways:
        #   mode 3 -> STA stays associated, session survives Wi-Fi toggles, but
        #             off-channel scans are gone (2.4 GHz APs disappear)
        #   mode 2 -> 2.4 GHz scan results return, but the STA cannot re-associate
        #             once a session re-prepares, so Wi-Fi drops
        # Neither is correct. The durable fix is kernel-side: teach the header
        # that 3 means "same149 SCC without DBS" (add 3 to the enabled() test and
        # to the sta == pas branch). Until that rebuild lands, keep 3 so Wi-Fi
        # and AirDrop both work; the missing 2.4 GHz scan list is the lesser evil.
        mode=3
        case "$class" in
            same149) policy=same149;;
            cross5g|band24|band6) policy=auto;;
            *) exit 8;;
        esac
        mkdir -m 700 "$S.preparing"
        boot_id > "$S.preparing/boot"
        getprop debug.op13.discovery > "$S.preparing/discovery"
        getprop debug.opairshare.standby > "$S.preparing/standby"
        printf '%s\n' "$freq" > "$S.preparing/frequency"
        printf '%s\n' "$coex_wifi_network" > "$S.preparing/network"
        printf '%s\n' "$class" > "$S.preparing/class"
        printf '%s\n' "$scope" > "$S.preparing/scope"
        printf '%s\n' "$policy" > "$S.preparing/policy"
        for knob in $knobs;do cat "$P/$knob" > "$S.preparing/$knob";done
        mv "$S.preparing" "$S"
        # Snapshot is committed before the first mutation. Failed writes retain it.
        setprop debug.op13.discovery "$policy"
        # [port-I] The injected DiscoveryPolicy reads debug.opairshare.discovery
        # only, while the module historically set debug.op13.discovery. Publish
        # both so the policy's enabled() check can ever be true.
        setprop debug.opairshare.discovery "$policy"
        echo "$mode" > "$P/passthru_sta_coexist"
        # [port-H] Only bypass the policy_mgr concurrency gate when there is no
        # STA to protect. With a STA present the gate must run, otherwise
        # policy_mgr never registers the STA/PAS pair. Without a STA the gate
        # would refuse the PAS outright and AirDrop would not start at all,
        # which is the normal no-Wi-Fi mode.
        case "$class" in
            disconnected|disabled)
                echo Y > "$P/passthru_awdl_allow_concurrent";;
            *)
                echo N > "$P/passthru_awdl_allow_concurrent";;
        esac
        echo Y > "$P/passthru_mgmt_home_channel"
        # Keep the selected fast profile across channels/bands.
        echo "COEX_UI_PREPARED frequency=$freq class=$class scope=$scope policy=$policy mode=$mode"
        ;;
    tick)
        [ -d "$S" ] || exit 0
        same_boot "$S/boot" || exit 8
        channel=$(cat "$P/opairshare_channel_state")
        matcher=$(cat "$P/opairshare_awdl_rx_mac_filter")
        # [port-C] wonder0 is mac80211's own monitor phy and keeps whatever
        # channel it was created on (observed 2437 MHz while the PAS vdev sat on
        # 5745). Every frame handed to mac80211 on the wrong channel is counted
        # by wonder0's TX stats but never reaches the air, so nothing advertises
        # and an iPhone cannot discover this device. Mirror the PAS channel.
        case "$channel" in
            *'freq='[0-9]*)
                pas_freq=$(printf '%s\n' "$channel" | sed -n 's/.*freq=\([0-9][0-9]*\).*/\1/p')
                case "$pas_freq" in
                    0|'') ;;
                    *)
                        if [ "$pas_freq" -ge 5000 ]; then
                            pas_chan=$(( (pas_freq - 5000) / 5 ))
                        elif [ "$pas_freq" -ge 2400 ]; then
                            pas_chan=$(( (pas_freq - 2407) / 5 ))
                        else
                            pas_chan=
                        fi
                        if [ -n "$pas_chan" ] &&
                           ! iw dev wonder0 info 2>/dev/null | grep -q "channel $pas_chan ";then
                            iw dev wonder0 set channel "$pas_chan" 2>/dev/null || true
                        fi;;
                esac;;
        esac
        case "$channel/$matcher" in
            *'accepting=1 '*'freq=5745/'*'armed=1 pending=0 active=1 fault=0 '*'freq=5745 '*)
                if [ "$(cat "$P/passthru_awdl_rx_ring_select")" != 1 ]; then
                    # Normal native Stop resets this session-owned selection.
                    echo 1 > "$P/passthru_awdl_rx_ring_select"
                fi;;
        esac
        ;;
    restore)
        [ -d "$S" ] || exit 0
        same_boot "$S/boot" || exit 8
        idle
        for knob in $knobs;do cat "$S/$knob" > "$P/$knob";done
        setprop debug.op13.discovery "$(cat "$S/discovery")"
        setprop debug.opairshare.standby "$(cat "$S/standby")"
        restored=$(mktemp -d "$S.restored-$(date +%s).XXXXXX")
        rmdir "$restored"
        mv "$S" "$restored"
        state_prune
        echo COEX_UI_RESTORED
        ;;
    prune) state_prune;;
    status)
        echo "coexist_enabled=$(if coex_available;then echo yes;else echo no;fi)"
        echo "coexist_requested=$(if coex_requested;then echo yes;else echo no;fi)"
        echo "coexist_session=$([ -d "$S" ] && echo owned || echo idle)"
        echo "coexist_scope=$(coex_scope)"
        echo "sta_class=$(if coex_wifi_read;then echo "$coex_wifi_class";else echo "${coex_wifi_class:-unknown}";fi)"
        echo 'supported_sta_mhz=2400-2484,5150-5925,5955-7125'
        ;;
    *) exit 2;;
esac
