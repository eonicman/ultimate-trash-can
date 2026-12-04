#!/usr/bin/env bash
# trashcan-cachyos.sh - finish a fresh CachyOS install on a 2013 Mac Pro (MacPro6,1).
# BETA. Part of the BBB "Ultimate Trash Can" scripts, stage 1.
#
#   ./trashcan-cachyos.sh              preview: look at this machine, show the plan, change nothing
#   sudo ./trashcan-cachyos.sh --apply carry out the plan
#   ./trashcan-cachyos.sh --report     print only the hardware report (used by later stages)
#
# Options for --apply:  --skip update|graphics|wifi|sleep   (repeatable)
#                       --yes     do not ask "proceed?" (pacman still asks its own questions)
#                       --force   run even if this is not a MacPro6,1
#
# It never edits the boot loader, partitions disks, or flashes firmware.
set -euo pipefail

SYS=${TC_SYS:-/sys}          # TC_* exist so the tests can point at a fake machine
ETC=${TC_ETC:-/etc}
PROC=${TC_PROC:-/proc}
MODDIR=${TC_MODULES:-/usr/lib/modules}

die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say()  { printf '%s\n' "$*"; }
head_() { printf '\n== %s\n' "$*"; }
read1() { if [ -r "$1" ]; then head -n1 "$1"; fi; }

mode=preview; yes=0; force=0; skip=" "
while [ $# -gt 0 ]; do
  case $1 in
    --apply) mode=apply;;
    --report) mode=report;;
    --yes) yes=1;;
    --force) force=1;;
    --skip) [ $# -ge 2 ] || die "--skip needs a name"
            case $2 in update|graphics|wifi|sleep) skip="$skip$2 ";; *) die "unknown step: $2";; esac; shift;;
    -h|--help) sed -n '2,13p' "$0"; exit 0;;
    *) die "unknown option: $1 (try --help)";;
  esac
  shift
done
skipped() { case "$skip" in *" $1 "*) return 0;; *) return 1;; esac; }

# ---------------------------------------------------------------- look
model=$(read1 "$SYS/class/dmi/id/product_name")
distro=$(sed -n 's/^ID=//p' "$ETC/os-release" 2>/dev/null | tr -d '"')
kernel=$(uname -r)
cpu=$(sed -n 's/^model name[^:]*: //p' "$PROC/cpuinfo" | head -1)
threads=$(grep -c '^processor' "$PROC/cpuinfo" || true)
avx2=no; grep -m1 '^flags' "$PROC/cpuinfo" | grep -qw avx2 && avx2=yes
ram_gb=$(awk '/^MemTotal/{printf "%d", $2/1048576 + 0.5}' "$PROC/meminfo")
iommu=off; [ -n "$(ls -A "$SYS/kernel/iommu_groups" 2>/dev/null)" ] && iommu=on

gpus=(); wifi=none
for d in "$SYS"/bus/pci/devices/*; do
  [ -r "$d/class" ] || continue
  class=$(read1 "$d/class"); ven=$(read1 "$d/vendor"); dev=$(read1 "$d/device")
  sub="$(read1 "$d/subsystem_vendor"):$(read1 "$d/subsystem_device")"
  drv=none; [ -e "$d/driver" ] && drv=$(basename "$(readlink -f "$d/driver")")
  case $class in
    0x03*) mon=""
           for c in "$d"/drm/card*/card*-*; do
             [ "$(read1 "$c/status")" = connected ] && mon="$mon${mon:+,}${c##*/card[0-9]-}"
           done
           gpus+=("$(basename "$d")|${ven#0x}:${dev#0x}|${sub//0x/}|$drv|${mon:-none}");;
    0x0280*) [ "${ven#0x}:${dev#0x}" = 14e4:43a0 ] && wifi="bcm4360|$drv";;
  esac
done

report() {
  say "model=$model"
  say "distro=$distro"
  say "kernel=$kernel"
  say "cpu=$cpu"
  say "threads=$threads"
  say "avx2=$avx2"
  say "ram_gb=$ram_gb"
  say "iommu=$iommu"
  say "wifi=${wifi%%|*}"
  local i=0 g addr id sub drv mon
  for g in ${gpus[@]+"${gpus[@]}"}; do
    IFS='|' read -r addr id sub drv mon <<<"$g"
    say "gpu$i=$addr id=$id subsystem=$sub driver=$drv monitors=$mon"; i=$((i+1))
  done
}
if [ "$mode" = report ]; then report; exit 0; fi

# ---------------------------------------------------------------- plan
say "BBB Ultimate Trash Can scripts - stage 1: CachyOS (beta)"
head_ "This machine"; report

problems=0
[ "$model" = "MacPro6,1" ] || { say "WARNING: this is not a MacPro6,1 (found '${model:-unknown}')."; problems=1; }
[ "$distro" = cachyos ]    || { say "WARNING: this is not CachyOS (found '${distro:-unknown}')."; problems=2; }

plan_update=0; plan_pkgs=(); plan_sleep=0
head_ "Plan"

if skipped update; then say "update    skipped"
else plan_update=1; say "update    bring CachyOS fully up to date (pacman -Syu)"; fi

if skipped graphics; then say "graphics  skipped"
else
  on_radeon=0
  for g in ${gpus[@]+"${gpus[@]}"}; do case $g in *"|radeon|"*) on_radeon=1;; esac; done
  plan_pkgs+=(vulkan-radeon vulkan-tools)
  say "graphics  make sure Vulkan for the FirePro cards is installed (vulkan-radeon, vulkan-tools)"
  if [ $on_radeon = 1 ]; then
    say "          NOTE: a card is on the old 'radeon' driver. Kernel 6.19 and newer picks 'amdgpu'"
    say "          by itself, so update, reboot and run this preview again. The script will not"
    say "          edit your boot loader."
  fi
fi

if skipped wifi; then say "wifi      skipped"
elif [ "$wifi" = none ]; then say "wifi      no Broadcom BCM4360 found, nothing to do"
else
  plan_pkgs+=(broadcom-wl-dkms)
  # DKMS builds the driver per kernel, so each installed kernel needs its headers.
  for f in "$MODDIR"/*/pkgbase; do
    [ -r "$f" ] && plan_pkgs+=("$(read1 "$f")-headers")
  done
  say "wifi      install the Broadcom driver and matching kernel headers"
fi

if skipped sleep; then say "sleep     skipped"
else
  plan_sleep=1
  say "sleep     turn off suspend and hibernate. On our test machine, waking from sleep hung it."
  say "          The screen can still blank. Undo: sudo systemctl unmask sleep.target suspend.target \\"
  say "          hibernate.target hybrid-sleep.target suspend-then-hibernate.target"
fi

if [ ${#plan_pkgs[@]} -gt 0 ]; then say; say "packages: ${plan_pkgs[*]}"; fi
say "audio, fans: left alone. The kernel recognises this Mac's audio, and the Mac's own controller runs the fan."

if [ "$mode" = preview ]; then
  head_ "Preview only - nothing was changed"
  say "To do it:  sudo $0 --apply"
  exit 0
fi

# ---------------------------------------------------------------- apply
if [ $problems -ne 0 ]; then
  [ "$distro" = cachyos ] || die "refusing to apply: this script is only for CachyOS"
  [ $force = 1 ] || die "refusing to apply on a non-MacPro6,1 (use --force if you are sure)"
fi
[ "${TC_TEST:-0}" = 1 ] || [ "$(id -u)" = 0 ] || die "run with sudo to apply"
if [ $yes = 0 ]; then
  printf '\nProceed with the plan above? [y/N] '; read -r ans || ans=n
  case $ans in y|Y|yes) ;; *) say "Stopped. Nothing was changed."; exit 0;; esac
fi

if [ $plan_update = 1 ]; then
  head_ "Updating"
  pacman -Syu || die "update failed; nothing else was changed. Fix pacman and run again."
fi
if [ ${#plan_pkgs[@]} -gt 0 ]; then
  head_ "Installing"
  # Never "pacman -Sy <pkg>": installing against a half-synced system breaks Arch-based distros.
  pacman -S --needed "${plan_pkgs[@]}" || die "package install failed"
fi
if [ $plan_sleep = 1 ]; then
  head_ "Turning off sleep"
  systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target
fi

head_ "Done"
say "Reboot, then run '$0' again (no sudo) to check the result."
