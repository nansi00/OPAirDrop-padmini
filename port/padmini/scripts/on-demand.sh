#!/system/bin/sh
# [port-V] Toggle on-demand PAS.
#
# With on-demand on, the PAS/wondertap vdev is created only while the share UI
# is open. Measured on this device: PAS alive 1.25 MB/s, PAS absent 24-35 MB/s,
# so idle Wi-Fi keeps full speed and the tablet becomes discoverable exactly
# when the user asks for it -- the same rule iOS applies to itself.
#
# With it off, the old resident behaviour returns: the session is prepared at
# boot and AirDrop stays discoverable at the cost of Wi-Fi throughput.
#
# The supervisor re-reads the marker every tick, so no restart is needed. When
# turning on-demand ON while a session is already prepared, the supervisor
# releases it on its next few ticks once the share UI is seen closed.
MODDIR=$(CDPATH= cd -- "${0%/*}/.." && pwd)
. "$MODDIR/bin/common.sh"
init_state

case "${1:-status}" in
    on)
        touch "$STATE/ondemand-pas"
        echo on-demand-pas=on
        ;;
    off)
        rm -f "$STATE/ondemand-pas"
        echo on-demand-pas=off
        ;;
    status)
        if [ -e "$STATE/ondemand-pas" ]; then
            echo on-demand-pas=on
        else
            echo on-demand-pas=off
        fi
        exit 0
        ;;
    *)
        echo "usage: $0 on|off|status" >&2
        exit 2
        ;;
esac

P=/sys/module/qca_cld3_wcn7750/parameters
ch=$(cat "$P/opairshare_channel_state" 2>/dev/null)
printf 'channel=%s\n' "$ch"
printf 'interfaces=%s\n' "$(ls /sys/class/net 2>/dev/null | grep -cE 'wondertap0|opairsharerx0')"
echo 'note: the session/channel state settles within a few supervisor ticks'
