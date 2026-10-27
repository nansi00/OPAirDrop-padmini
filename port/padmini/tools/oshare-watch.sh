#!/system/bin/sh
# Watch the OPPO OSHARE visibility settings for changes.
#
# The share-visibility dialog offers 所有人 (everyone, 10 min) / 仅限联系人
# (contacts) / 接收关闭 (off). The mapping to settings keys is not documented;
# this prints a line whenever any candidate key changes so the mapping can be
# read off a single manual pass instead of guessing.
#
# Usage: oshare-watch.sh [seconds]
DUR=${1:-180}
end=$(( $(date +%s) + DUR ))
prev=""
echo "watching ${DUR}s; toggling 所有人 -> 仅限联系人 -> 接收关闭 now"
while [ "$(date +%s)" -lt "$end" ]; do
    s=$(settings get system oshare_state 2>/dev/null)
    a=$(settings get system oshare_active_state 2>/dev/null)
    p=$(settings get system oshare_permission_state 2>/dev/null)
    ios=$(settings get global oshare_ios_wlan_transfering 2>/dev/null)
    cur="state=$s active=$a perm=$p ios=$ios"
    if [ "$cur" != "$prev" ]; then
        printf '%s  %s\n' "$(date +%H:%M:%S)" "$cur"
        prev="$cur"
    fi
    sleep 1
done
echo "watch finished"
