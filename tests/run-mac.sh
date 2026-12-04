#!/usr/bin/env bash
# Stage 2 sizing and safety checks against fake machines. reims-ctl is a stub that records calls.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); S=$here/../macos/trashcan-mac.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fails=0
ok()  { echo "ok   $1"; }; bad() { echo "FAIL $1"; fails=$((fails+1)); }
has()  { case "$2" in *"$3"*) ok "$1";; *) bad "$1 (missing: $3)"; printf '%s\n' "$2" | tail -5;; esac; }
mk() { # root threads memkB kernel flags model
  local r=$1; rm -rf "$r"; mkdir -p "$r/sys/class/dmi/id" "$r/sys/module/kvm/parameters" "$r/etc" "$r/proc" "$r/dev" "$r/bin" "$r/drv" "$r/home"
  echo "$6" > "$r/sys/class/dmi/id/product_name"; echo ID=cachyos > "$r/etc/os-release"; echo Y > "$r/sys/module/kvm/parameters/ignore_msrs"; : > "$r/dev/kvm"
  for i in $(seq "$2"); do printf 'processor : %s\nmodel name : Fake\nflags : %s\n' $i "$5"; done > "$r/proc/cpuinfo"; echo "MemTotal: $3 kB" > "$r/proc/meminfo"
  for a in 02:128:129:no 06:127:128:yes; do IFS=: read -r bus sub node mon <<<"$a"; d=$r/sys/bus/pci/devices/0000:$bus:00.0; mkdir -p "$d/drm/renderD$node" "$d/drm/card$bus/card$bus-DP-1"
    echo 0x030000 > $d/class; echo 0x1002 > $d/vendor; echo 0x6798 > $d/device; echo 0x106b > $d/subsystem_vendor; echo 0x0$sub > $d/subsystem_device
    if [ $mon = yes ]; then echo connected; else echo disconnected; fi > "$d/drm/card$bus/card$bus-DP-1/status"; done
  printf '#!/bin/sh\necho %s\n' "$4" > "$r/bin/uname"; printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$r" > "$r/bin/reims-ctl"; chmod +x "$r/bin/"*; : > "$r/calls"
}
run() { local r=$1; shift; HOME=$r/home PATH="$r/bin:$PATH" TC_TEST=1 TC_SYS=$r/sys TC_ETC=$r/etc TC_PROC=$r/proc TC_DEV=$r/dev TC_MODULES=$r/mod TC_REPORT=$r/report.txt REIMS_DIR=$r/none bash "$S" "$@" 2>&1; }
size() { mk $T/s $1 $2 7.3.5 "fpu avx" MacPro6,1; o=$(run $T/s); has "$1 threads, $3" "$o" "cpus     $3"; has "$1 threads memory $4" "$o" "memory   $4"; }
size 8  12582912  4  8G
size 12 33554432  4  8G
size 16 67108864  6  16G
size 24 132120576 10 16G
mk $T/a 24 132120576 7.3.5 "fpu avx" MacPro6,1; o=$(run $T/a)
has "picks the monitor's card" "$o" "monitor  on 0000:06:00.0 (renderD128)"
has "no AVX2 needs fix" "$o" "boot fix needed"
[ ! -s $T/a/calls ] && ok "preview calls nothing" || bad "preview calls nothing"
mk $T/b 24 132120576 7.3.5 "fpu avx avx2" MacPro6,1; has "AVX2 needs no fix" "$(run $T/b)" "boot fix not needed"
mk $T/c 24 132120576 7.1.9 "fpu avx" MacPro6,1; o=$(run $T/c create --yes); has "old kernel blocks create" "$o" "needs 7.2"
[ ! -s $T/c/calls ] && ok "blocked create calls nothing" || bad "blocked create calls nothing"
mk $T/d 24 132120576 6.19.0 "fpu avx" MacPro6,1; has "6.19 blocked too" "$(run $T/d)" "BLOCKED: kernel 6.19.0"
mk $T/e 24 132120576 8.0.1 "fpu avx" MacPro6,1; case "$(run $T/e)" in *BLOCKED*) bad "8.0 allowed";; *) ok "8.0 allowed";; esac
mk $T/f 24 132120576 7.3.5 "fpu avx" iMac14,2; has "other Mac blocked" "$(run $T/f start)" "not a MacPro6,1"
has "bad name rejected" "$(run $T/a create '../x')" "VM name"
has "bad macOS rejected" "$(run $T/a --macos ventura)" "sequoia or tahoe"
o=$(printf 'recovery\nit froze\n' | run $T/a report); r=$(cat $T/a/report.txt)
has "report has answers" "$r" "notes: it froze"; has "report says nothing sent" "$o" "Nothing was sent"
[ $(wc -c < $T/a/report.txt) -le 2000 ] && ok "report fits the 2000-character box" || bad "report too long"
echo; [ $fails = 0 ] && echo "all tests passed" || echo "$fails test(s) FAILED"; exit $fails
