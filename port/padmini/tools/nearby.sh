#!/system/bin/sh
# List nearby AirDrop-capable devices and whether the pad can send to them.
#
# Visibility is readable from the mDNS TXT record that mosey already resolved:
#   _dc=2  the peer reveals its name -> "Everyone" -> the pad can send to it
#   _dc=1  the peer stays anonymous  -> "Contacts only" -> the pad cannot send,
#          because iOS silently drops share requests from non-contacts
#   no _dc (e.g. flags=489)          -> not an Apple advertisement (our own
#                                       Android OShare beacon or similar)
#
# isLost=true means the record already expired: iOS re-arms "Everyone" for only
# 10 minutes and then falls back to Contacts only, so entries go stale on their
# own.
COMP=com.google.android.mosey/.ExternalSharingService

dumpsys activity service "$COMP" 2>/dev/null | awk '
BEGIN {
    RS = "NsdResolvedTarget\\("
    printf "%-22s %-12s %-10s %s\n", "设备", "可见性", "记录", "能否发送"
    sep = ""
    for (i = 0; i < 60; i++) sep = sep "-"
    print sep
    total = 0; sendable = 0; contacts = 0
}
NR > 1 {
    name = ""; dc = "-"; lost = "?"
    if (match($0, /deviceName=[^,)]*[^,)]/)) name = substr($0, RSTART + 11, RLENGTH - 11)
    if (match($0, /_dc=[0-9]+/))            dc   = substr($0, RSTART + 4, RLENGTH - 4)
    if (match($0, /isLost=[a-z]+/))         lost = substr($0, RSTART + 7, RLENGTH - 7)
    if (name == "") name = "(匿名)"
    total++

    if (dc == "2") {
        if (lost == "true") { mode = "所有人"; rec = "已过期"; can = "否（记录过期）" }
        else                { mode = "所有人"; rec = "有效";   can = "可以"; sendable++ }
    } else if (dc == "1") {
        mode = "仅联系人"; rec = (lost == "true" ? "已过期" : "有效")
        can = "否（仅联系人）"; contacts++
    } else {
        mode = "未知"; rec = (lost == "true" ? "已过期" : "有效"); can = "否（非 Apple 设备）"
    }
    printf "%-22s %-12s %-10s %s\n", name, mode, rec, can
}
END {
    print ""
    printf "共 %d 条记录：可发送 %d，仅联系人 %d\n", total, sendable, contacts
    if (contacts > 0 && sendable == 0)
        print "提示：附近只有「仅联系人」设备，pad 无法主动发送。请改用对端发起，或让对方临时切到「所有人（10 分钟）」。"
}
'
