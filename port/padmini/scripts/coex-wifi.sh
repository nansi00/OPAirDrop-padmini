#!/system/bin/sh
# Sourced after common.sh. Read-only connection checks; never change Wi-Fi.
#
# AWDL is pinned to 5745 MHz while the STA may stay on any 2.4/5/6 GHz channel;
# the firmware chooses SCC, MCC or DBS. This helper only classifies the current
# association. It never returns a value that authorizes a Wi-Fi change.
#
# coex_wifi_class:
#   same149      5745 MHz, same channel as AWDL
#   cross5g      another 5 GHz channel
#   band24       2.4 GHz
#   band6        6 GHz
#   disconnected enabled but not associated
#   disabled     framework Wi-Fi disabled
#   unsupported  a frequency outside the supported bands
#
# Return 0 when the state is understood and can be served by the mode selected
# by coex_scope(), 1 for an understood state that the current scope excludes,
# and 2 when the framework state cannot be confirmed.

# [port-B] True while a PAS/AWDL session owns the vdev and is accepting frames.
# On this platform the provider drops the STA association as soon as the PAS
# vdev is armed on 5745 - exactly like OPPO Share's own Wi-Fi P2P transfers.
# An armed, healthy PAS session is still fully servable, so callers must not
# treat the missing STA association as "no service".
pas_session_armed() {
    pas_params=/sys/module/qca_cld3_wcn7750/parameters
    [ -r "$pas_params/opairshare_channel_state" ] || return 1
    grep -q 'accepting=1' "$pas_params/opairshare_channel_state" 2>/dev/null || return 1
    grep -q 'fault=0 error=0' "$pas_params/opairshare_channel_state" 2>/dev/null || return 1
    return 0
}

coex_wifi_read() {
    coex_wifi_frequency=
    coex_wifi_network=
    coex_wifi_class=
    coex_wifi_band=
    coex_wifi_reason=wifi_unavailable
    coex_wifi_text=$(framework timeout 5 cmd wifi status 2>/dev/null) || return 2
    case "$coex_wifi_text" in
        'Wifi is disabled'*)
            coex_wifi_class=disabled;coex_wifi_band=none
            coex_wifi_reason=wifi_disabled;return 1;;
        'Wifi is enabled'*) ;;
        *) return 2;;
    esac
    if ! printf '%s\n' "$coex_wifi_text" | grep -q '^Wifi is connected to ';then
        # [port-B] Retain the owned session while the PAS vdev is armed: the
        # provider took the STA down on purpose and the snapshot still describes
        # the plan we are serving. Without this the supervisor tears everything
        # down and re-prepares forever (observed 5-7 s cycle).
        if pas_session_armed && [ -r "$STATE/coex-session/frequency" ] &&
           [ -r "$STATE/coex-session/class" ] &&
           [ -r "$STATE/coex-session/network" ];then
            coex_wifi_frequency=$(cat "$STATE/coex-session/frequency")
            coex_wifi_network=$(cat "$STATE/coex-session/network")
            coex_wifi_class=$(cat "$STATE/coex-session/class")
            case "$coex_wifi_class" in
                same149|cross5g) coex_wifi_band=5g;;
                band24) coex_wifi_band=2.4g;;
                band6) coex_wifi_band=6g;;
                *) coex_wifi_class=same149;coex_wifi_band=5g;;
            esac
            coex_wifi_reason=
            return 0
        fi
        coex_wifi_class=disconnected;coex_wifi_band=none
        coex_wifi_reason=wifi_disconnected;return 1
    fi
    coex_wifi_frequency=$(printf '%s\n' "$coex_wifi_text" | sed -n 's/.*Frequency: \([0-9][0-9]*\)MHz.*/\1/p' | head -1)
    coex_wifi_network=$(printf '%s\n' "$coex_wifi_text" | sed -n 's/.*Net ID: \([0-9][0-9]*\).*/\1/p' | head -1)
    [ -n "$coex_wifi_frequency" ] || return 2
    case "$coex_wifi_frequency" in
        5745)
            coex_wifi_class=same149;coex_wifi_band=5g;;
        *)
            coex_wifi_band=$(awk -v f="$coex_wifi_frequency" 'BEGIN {
                if (f >= 2400 && f <= 2484) print "2.4g";
                else if (f >= 5150 && f <= 5925) print "5g";
                else if (f > 5925 && f <= 7125) print "6g";
            }')
            case "$coex_wifi_band" in
                2.4g) coex_wifi_class=band24;;
                5g) coex_wifi_class=cross5g;;
                6g) coex_wifi_class=band6;;
                *)
                    coex_wifi_class=unsupported;coex_wifi_band=none
                    coex_wifi_reason=wifi_unsupported;return 1;;
            esac;;
    esac
    [ -n "$coex_wifi_network" ] &&
        printf '%s\n' "$coex_wifi_text" | grep -q 'Supplicant state: COMPLETED' || return 2
    coex_wifi_reason=
}

# Coexistence is always enabled and follows every supported STA band.
coex_scope() { echo auto; }
coex_requested() { return 0; }
coex_wifi_eligible() {
    coex_wifi_read || return 1
    # [port-P] Radio on but not associated must not arm the session. While a PAS
    # vdev exists an unassociated STA scan is rejected outright
    # (wlan_hdd_scan.c:539), so arming here removes the only way back: no scan,
    # no association, no way to connect, and the session never releases because
    # the disconnection is what would release it. Skip arming and let the
    # framework associate first; the class turns same149 within seconds and the
    # session arms then.
    #
    # class=disabled (radio off, i.e. the deliberate no-Wi-Fi mode) is still
    # eligible on purpose: that mode exists to provide AirDrop without Wi-Fi.
    [ "$coex_wifi_class" = disconnected ] && return 1
    return 0
}

coex_available() {
    coex_requested && [ ! -e "$STATE/coex-wifi-blocked" ] &&
        [ ! -e "$STATE/coex-session/invalidated" ] && coex_wifi_eligible
}
