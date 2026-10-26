#!/bin/bash
# 对照实验：官方 pad_mini 基线 + 27 改动，用「正确配方」重编
set -u
export LC_ALL=C
export PATH=/opt/p69/clang19-bin:$PATH
export CC=clang CXX=clang++
KSRC=/opt/p0-6.12.38/src/common
A=/opt/build-official/wlan
CMN="$A/qca-wifi-host-cmn"
SHIM=/opt/p69/qca-shim
OUT=/mnt/c/Users/Mao/Documents/padmini-airdrop/_rel1031/build_repl_padmini
LOG=/opt/build-official/padmini.log
WLAN_MOD=qca_cld3_wcn7750

echo "########## 0. 核对基线身份 ##########"
echo "  A = $A"
echo "  文件数 = $(find "$A" -type f | wc -l)"
echo "  opairshare 命中 = $(grep -rli opairshare "$A" 2>/dev/null | wc -l)"
echo "  pad_mini 独有 DTS: $(ls "$A"/wlan-devicetree/oplus/tablet-canoe-peach-cnss-overlay.dts 2>/dev/null | wc -l) 个"
echo "  KSRC = $KSRC (SUBLEVEL=$(grep -E '^SUBLEVEL' "$KSRC/Makefile" | awk '{print $3}'))"
echo "  FIX 版 defconfig = $(wc -l < "$A/qcacld-3.0/configs/canoe_gki_wcn7750_defconfig") 行"

echo
echo "########## 1. 确保 autoconf.h 两个宏在 ##########"
AH=$KSRC/include/generated/autoconf.h
[ -f "$AH.bak" ] || cp "$AH" "$AH.bak"
add_def() {
    if grep -q "^#define $1 " "$AH"; then sed -i "s|^#define $1 .*|#define $1 1|" "$AH"
    else echo "#define $1 1" >> "$AH"; fi
}
add_def CONFIG_NL80211_TESTMODE
add_def CONFIG_DEBUG_INFO_BTF_MODULES
grep -cE '^#define (CONFIG_NL80211_TESTMODE|CONFIG_DEBUG_INFO_BTF_MODULES)' "$AH" | sed 's/^/  命中 = /'

echo
echo "########## 2. shim 指向本树 ##########"
PINC="$A/platform/inc"
rm -rf "$SHIM"; mkdir -p "$SHIM/net"
ln -sf "$PINC" "$SHIM/platform_inc"
ln -sf "$PINC/cnss_prealloc.h" "$SHIM/cnss_prealloc.h"
ln -sf "$PINC/cnss_utils.h" "$SHIM/cnss_utils.h"
ln -sf "$PINC/cnss2.h" "$SHIM/net/cnss2.h"
echo "  ok: $(ls "$SHIM" | tr '\n' ' ')"

echo
echo "########## 3. 环境 ##########"
DEFCONFIG="$A/qcacld-3.0/configs/canoe_gki_wcn7750_defconfig"
set -a
while IFS= read -r line; do case "$line" in CONFIG_*=*) export "$line" ;; esac; done < "$DEFCONFIG"
set +a
export CONFIG_QCA_CLD_WLAN=m CONFIG_CNSS_OUT_OF_TREE=y
export CONFIG_DRIVER_PASSTHRU_MODE=y CONFIG_WONDER_SUPPORT=y
KCFLAGS_QCA="-std=gnu11 -DOPLUS_BUG_STABILITY -DCONFIG_ARM_SMMU=1 -DENABLE_SMMU_S1_TRANSLATION \
-Wno-error -Wno-enum-compare -Wno-missing-prototypes \
-fno-sanitize=shadow-call-stack -fsanitize=kcfi -fsanitize-cfi-icall-experimental-normalize-integers \
-I$SHIM -I$SHIM/platform_inc -I$CMN/qdf/inc -I$CMN/qdf/linux/src -I$CMN/utils/sys"

echo
echo "########## 4. Module.symvers ##########"
cp /mnt/c/Users/Mao/Documents/padmini-airdrop/_rel1031/dev_symvers_full.txt "$KSRC/Module.symvers"
echo "  行数 = $(wc -l < "$KSRC/Module.symvers")"

echo
echo "########## 5. 清理并编译 ##########"
rm -f "$A/qcacld-3.0/$WLAN_MOD.ko" "$A/qcacld-3.0/$WLAN_MOD.mod"* "$A/qcacld-3.0/wlan.ko" "$A/qcacld-3.0/wlan.mod"* 2>/dev/null
find "$A/qcacld-3.0" -name '*.o' -delete 2>/dev/null
find "$A/qcacld-3.0" -name '.*.cmd' -delete 2>/dev/null
find "$CMN" -name '*.o' -delete 2>/dev/null
find "$CMN" -name '.*.cmd' -delete 2>/dev/null
date '+  开始 %H:%M:%S'
make -j20 -C "$KSRC" ARCH=arm64 LLVM=1 CROSS_COMPILE=aarch64-linux-gnu- \
    CC_FLAGS_SCS= M="$A/qcacld-3.0" WLAN_ROOT="$A/qcacld-3.0" MODNAME="$WLAN_MOD" \
    WLAN_COMMON_ROOT=../qca-wifi-host-cmn WLAN_COMMON_INC="$CMN" KBUILD_MODPOST_WARN=1 \
    KCFLAGS="$KCFLAGS_QCA" modules > "$LOG" 2>&1
RC=$?
date '+  结束 %H:%M:%S'
echo "  make rc=$RC   error 数 = $(grep -cE 'error:' "$LOG" 2>/dev/null)"

echo
echo "########## 6. 结果与 CRC ##########"
KO="$A/qcacld-3.0/$WLAN_MOD.ko"
if [ -f "$KO" ]; then
  echo "  ✅ 编译成功"
  aarch64-linux-gnu-strip --strip-debug "$KO"
  mkdir -p "$OUT"; cp -f "$KO" "$OUT/"
  S=$(stat -c %s "$OUT/$WLAN_MOD.ko")
  echo "     strip 后 size=$S"
  echo "     vermagic: $(strings "$OUT/$WLAN_MOD.ko" | grep -m1 '^vermagic=')"
  echo "     md5: $(md5sum "$OUT/$WLAN_MOD.ko" | cut -d' ' -f1)"
  echo "     passthru_ 参数数: $(strings "$OUT/$WLAN_MOD.ko" | grep -c '^parm=passthru_')"
  aarch64-linux-gnu-objcopy -O binary --only-section=__versions "$OUT/$WLAN_MOD.ko" /tmp/pv2.bin 2>/dev/null
  python3 - <<'PY'
import struct
d = open('/tmp/pv2.bin','rb').read()
n = len(d)//64
dev = {}
for line in open('/mnt/c/Users/Mao/Documents/padmini-airdrop/_rel1031/dev_symvers_full.txt', encoding='utf-8', errors='replace'):
    p = line.rstrip('\n').split('\t')
    if len(p) >= 2:
        try: dev[p[1]] = int(p[0], 16)
        except: pass
mis = 0; miss = 0
for i in range(0, len(d), 64):
    crc = struct.unpack('<Q', d[i:i+8])[0] & 0xffffffff
    nm = d[i+8:i+64].split(b'\0')[0].decode('ascii','replace')
    if nm not in dev: miss += 1
    elif dev[nm] != crc: mis += 1
print(f"     __versions={n}  CRC不一致={mis}  设备表无={miss}")
print(f"     module_layout=0x{dev.get('module_layout',0):08x} (设备值)")
PY
else
  echo "  ❌ 未生成"
  grep -E 'error:' "$LOG" | head -12 | sed 's/^/    /'
fi
