#!/system/bin/sh
set -eu
MODDIR=$(CDPATH= cd -- "${0%/*}/.." && pwd)
. "$MODDIR/bin/common.sh"
records=$(framework timeout 8 dumpsys activity service "$COMP") || exit 9
# [port-E] Strong evidence first: a transfer really is in flight.
# NOTE: an "Active Transfers (N)" entry can be a completed one still parked in the
# list (observed: isTransferFinished=true). Only an unfinished transfer blocks.
if printf '%s\n' "$records" | grep -Eq 'activeTransfers=\[[^]]+\]|Receive provider transferring: true|isTransferFinished=false';then
    rm -f "$STATE/transfer-weak-since"
    echo 'Active transfer; refusing session/stack change';exit 9
fi
# [port-E] Weak evidence alone (session busy / isTransferFinished=false) can linger
# long after a transfer finished. Refusing on it forever used to wedge the whole
# stack in opairshare_channel_state fault=1 and killed the supervisor.
if printf '%s\n' "$records" | grep -Eq 'OPAIRSHARE_RECEIVE busy=1([[:space:]]|$)|isTransferFinished=false';then
    weak_now=$(awk '{printf "%.0f",$1}' /proc/uptime) || weak_now=0
    weak_since=$(cat "$STATE/transfer-weak-since" 2>/dev/null || true)
    case "$weak_since" in ''|*[!0-9]*) printf '%s\n' "$weak_now" > "$STATE/transfer-weak-since";weak_since=$weak_now;; esac
    if [ $((weak_now - weak_since)) -lt 60 ];then
        echo 'Transfer state not settled yet; retaining session';exit 9
    fi
    echo 'Weak transfer state older than 60s with no active transfer; releasing'
    rm -f "$STATE/transfer-weak-since"
    exit 0
fi
rm -f "$STATE/transfer-weak-since"
if [ -z "$records" ];then
    [ -z "$(pidof "$PKG" || true)" ] && exit 0
    echo 'Empty provider dump while process exists; retaining session';exit 9
fi
if printf '%s\n' "$records" | grep -Eq '^No services match:|^No service found';then
    exit 0
fi
if printf '%s\n' "$records" | grep -q 'ExternalSharingService state:' &&
   printf '%s\n' "$records" | grep -q 'Receive provider transferring: false';then
    # [port-E] Do NOT require "Active Transfers (0)". A finished transfer is left
    # parked in that list with isTransferFinished=true, and demanding an empty
    # list made `control.sh start` fail at its very first step with rc 9
    # ("Unrecognized provider transfer state") until the mosey process was
    # restarted. Every unfinished-transfer signal was already rejected above, so
    # reaching this point means the session is idle regardless of the count.
    exit 0
fi
echo 'Unrecognized provider transfer state; retaining session';exit 9
