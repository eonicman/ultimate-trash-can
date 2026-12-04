#!/usr/bin/env bash
# Tests stage 1 against a fake Trash Can. pacman and systemctl are stubs that only record calls.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); S=$here/../cachyos/trashcan-cachyos.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fails=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails+1)); }
has()  { case "$2" in *"$3"*) ok "$1";; *) bad "$1 (missing: $3)";; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1 (unexpected: $3)";; *) ok "$1";; esac; }

mk() { # root model distro gpudriver
  local r=$1; rm -rf "$r"; mkdir -p "$r/sys/class/dmi/id" "$r/etc" "$r/proc" "$r/mod/7.0-cachyos" "$r/sys/kernel/iommu_groups/0" "$r/drv/$4" "$r/drv/wl" "$r/bin"
  echo "$2" > "$r/sys/class/dmi/id/product_name"; echo "ID=$3" > "$r/etc/os-release"
  printf 'processor : 0\nmodel name : Fake Xeon\nflags : fpu avx\n' > "$r/proc/cpuinfo"
  echo 'MemTotal: 67108864 kB' > "$r/proc/meminfo"; echo linux-cachyos > "$r/mod/7.0-cachyos/pkgbase"
  pci() { local d=$r/sys/bus/pci/devices/$1; mkdir -p "$d"; echo $2 > "$d/class"; echo $3 > "$d/vendor"; echo $4 > "$d/device"; echo $5 > "$d/subsystem_vendor"; echo $6 > "$d/subsystem_device"; ln -s "$r/drv/$7" "$d/driver"; }
  pci 0000:02:00.0 0x030000 0x1002 0x6798 0x106b 0x0128 "$4"
  pci 0000:06:00.0 0x030000 0x1002 0x6798 0x106b 0x0127 "$4"
  pci 0000:0d:00.0 0x028000 0x14e4 0x43a0 0x106b 0x0135 wl
  mkdir -p "$r/sys/bus/pci/devices/0000:06:00.0/drm/card1/card1-HDMI-A-1"; echo connected > "$r/sys/bus/pci/devices/0000:06:00.0/drm/card1/card1-HDMI-A-1/status"
  for c in pacman systemctl; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n[ -e "%s/fail-%s" ] && exit 1\nexit 0\n' $c "$r" "$r" $c > "$r/bin/$c"; chmod +x "$r/bin/$c"; done
  : > "$r/calls"
}
run() { local r=$1; shift; PATH="$r/bin:$PATH" TC_TEST=1 TC_SYS=$r/sys TC_ETC=$r/etc TC_PROC=$r/proc TC_MODULES=$r/mod bash "$S" "$@" 2>&1; }

R=$T/a; mk $R MacPro6,1 cachyos amdgpu
o=$(run $R); has "preview shows both cards apart by subsystem" "$o" "subsystem=106b:0127"
has "preview finds the monitor" "$o" "monitors=HDMI-A-1"
has "preview plans wifi headers" "$o" "linux-cachyos-headers"
hasnt "no radeon note on amdgpu" "$o" "old 'radeon'"
[ ! -s $R/calls ] && ok "preview runs nothing" || bad "preview runs nothing"
o=$(echo n | run $R --apply); has "answering no stops" "$o" "Nothing was changed"
[ ! -s $R/calls ] && ok "no calls after no" || bad "no calls after no"
o=$(run $R --apply --yes); c=$(cat $R/calls)
has "apply updates" "$c" "pacman -Syu"
has "apply installs" "$c" "pacman -S --needed vulkan-radeon vulkan-tools broadcom-wl-dkms linux-cachyos-headers"
has "apply masks sleep" "$c" "systemctl mask sleep.target"
: > $R/calls; run $R --apply --yes --skip sleep --skip wifi --skip update >/dev/null; c=$(cat $R/calls)
hasnt "skip sleep" "$c" systemctl; hasnt "skip wifi" "$c" broadcom; hasnt "skip update" "$c" "-Syu"
: > $R/calls; touch $R/fail-pacman; o=$(run $R --apply --yes); rc=$?; c=$(cat $R/calls)
[ $rc != 0 ] && ok "failed update exits non-zero" || bad "failed update exits non-zero"
hasnt "failed update stops before sleep" "$c" systemctl; hasnt "failed update stops before install" "$c" "--needed"

R=$T/b; mk $R MacPro6,1 cachyos radeon; o=$(run $R); has "radeon note" "$o" "old 'radeon'"
R=$T/c; mk $R iMac14,2 cachyos amdgpu; o=$(run $R --apply --yes); has "other Mac refused" "$o" "refusing to apply"
[ ! -s $R/calls ] && ok "other Mac untouched" || bad "other Mac untouched"
o=$(run $R --apply --yes --force); has "force allows it" "$o" "Done"
R=$T/d; mk $R MacPro6,1 ubuntu amdgpu; o=$(run $R --apply --yes --force); has "other distro refused even with force" "$o" "only for CachyOS"
[ ! -s $R/calls ] && ok "other distro untouched" || bad "other distro untouched"
o=$(run $R --skip nonsense); has "unknown step rejected" "$o" "unknown step"
echo; [ $fails = 0 ] && echo "all tests passed" || echo "$fails test(s) FAILED"; exit $fails
