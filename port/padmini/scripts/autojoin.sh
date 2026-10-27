#!/system/bin/sh
# Re-assert the framework's global Wi-Fi autojoin flag.
#
# mosey's provider turns global autojoin off shortly after it starts, and an
# LSPosed module scoped to mosey triggers a second call from another thread that
# does not pass through mosey's patched byt.q(Z) helper. With the flag off the
# framework stops picking networks, so once a session rebuild drops the STA the
# link never comes back and Wi-Fi looks dead until the user taps the network.
#
# There is no shell command for this flag, so this wraps the app_process helper
# payload/native/autojoin-keep.jar. Verified on OPD2515 / SDK 37:
#   set 0 -> mAutoJoinEnabled=false, set 1 -> mAutoJoinEnabled=true
set -eu
MODDIR=$(CDPATH= cd -- "${0%/*}/.." && pwd)
. "$MODDIR/bin/common.sh"
init_state
JAR="$MODDIR/payload/native/autojoin-keep.jar"

[ -f "$JAR" ] || { echo 'AUTOJOIN_HELPER_MISSING'; exit 3; }

restore() {
    out=$(CLASSPATH="$JAR" /system/bin/timeout -k 2 15 /system/bin/app_process \
        /system/bin OPAirShareAutojoin 1 2>&1) || {
        echo "AUTOJOIN_RESTORE_FAILED: $out"
        return 1
    }
    printf '%s\n' "$(awk '{printf "%.0f", $1}' /proc/uptime)" > "$STATE/autojoin-restored"
    return 0
}

case "${1:-ensure}" in
    ensure)
        # Idempotent. The caller rate limits; logging every call would flood the
        # supervisor log, so record only the timestamp.
        restore || exit 1
        ;;
    status)
        echo "autojoin_restored_at=$(cat "$STATE/autojoin-restored" 2>/dev/null || echo never)"
        ;;
    *)
        echo 'Usage: autojoin.sh ensure|status' >&2
        exit 2
        ;;
esac
