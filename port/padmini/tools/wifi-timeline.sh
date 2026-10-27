#!/system/bin/sh
# Timeline probe for the Wi-Fi <-> AirDrop interaction.
#
# Toggles the radio off and back on while sampling, so the flapping described by
# the user (brief 2.4 GHz, drop, AirDrop start, 5 GHz, repeated reconnects) shows
# up as a sequence instead of a guess. Read-only apart from the two toggles.
D=/data/adb/modules/opairshare
P=/sys/module/qca_cld3_wcn7750/parameters
COMP=com.google.android.mosey/.ExternalSharingService

state() {
    w=$(cmd wifi status 2>/dev/null | head -1)
    case "$w" in
        *enabled*) won=1;;
        *disabled*) won=0;;
        *) won=?;;
    esac
    net=$(ping -c 1 -W 1 192.168.0.1 >/dev/null 2>&1 && echo ok || echo --)
    ch=$(sed -n 's/.*accepting=\([0-9]\).*/a=\1/p' "$P/opairshare_channel_state" 2>/dev/null)
    freq=$(sed -n 's/.*freq=\([0-9]*\).*/\1/p' "$P/opairshare_channel_state" 2>/dev/null)
    adv=$(dumpsys activity service "$COMP" 2>/dev/null | grep -c 'mDNS advertising: true')
    tgt=$(dumpsys activity service "$COMP" 2>/dev/null | grep -c 'ShareTarget<')
    cls=$(cat "$D/coex-session/class" 2>/dev/null || echo -)
    printf 't=%03ds radio=%s net=%s %s freq=%s adv=%s targets=%s class=%s\n' \
        "$1" "$won" "$net" "$ch" "${freq:--}" "$adv" "$tgt" "$cls"
}

echo "=== baseline ==="
state 0
state 3
state 6
echo "=== t=8: radio OFF (svc wifi disable) ==="
svc wifi disable
i=11
while [ "$i" -le 38 ]; do state "$i"; sleep 3; i=$((i+3)); done
echo "=== t=40: radio ON (svc wifi enable) ==="
svc wifi enable
while [ "$i" -le 110 ]; do state "$i"; sleep 3; i=$((i+3)); done
echo "=== supervisor tail ==="
tail -12 "$D/supervisor.log" 2>/dev/null
