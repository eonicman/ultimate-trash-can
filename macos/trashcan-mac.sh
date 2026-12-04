#!/usr/bin/env bash
# trashcan-mac.sh - a hardware-aware macOS virtual machine on a 2013 Mac Pro running CachyOS.
# BETA. BBB "Ultimate Trash Can" scripts, stage 2. Run as your normal user, not with sudo.
#
#   ./trashcan-mac.sh                 preview: check this machine and show the VM it would make
#   ./trashcan-mac.sh install         fetch and build reims-vgpu (upstream; it asks for sudo itself)
#   ./trashcan-mac.sh create [NAME]   make the VM, then apply the no-AVX2 boot fix
#   ./trashcan-mac.sh fix [NAME]      apply the boot fix again (after reims-ctl remakes OpenCore)
#   ./trashcan-mac.sh start [NAME]    boot it (from a desktop session)
#   ./trashcan-mac.sh check [NAME]    which graphics card the running VM is really using
#   ./trashcan-mac.sh report [NAME]   write a results file you can send us
#
# Options: --macos sequoia|tahoe (default sequoia)  --cpus N  --memory NG  --disk NG
#          --yes   do not ask "proceed?"
# NAME defaults to "trashcan". macOS is downloaded from Apple; we ship no Apple files.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
STAGE1=$here/../cachyos/trashcan-cachyos.sh
REIMS_URL=https://github.com/steelbrain/reims-vgpu.git
REIMS_COMMIT=3731afd9b      # the build our working VM runs on
REIMS_DIR=${REIMS_DIR:-$HOME/reims-vgpu}
KEXT_CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/trashcan/kexts
SYS=${TC_SYS:-/sys}; DEV=${TC_DEV:-/dev}; PROC=${TC_PROC:-/proc}
CPU_ARGS='-cpu host,kvm=on,vendor=GenuineIntel,+invtsc,vmware-cpuid-freq=on,+ssse3,+sse4.2,+popcnt,+avx,+aes,+xsave,+xsaveopt,check'
PATH=$PATH:$HOME/.cargo/bin

die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say()  { printf '%s\n' "$*"; }
head_() { printf '\n== %s\n' "$*"; }

cmd=preview; name=trashcan; macos=sequoia; cpus=; memory=; disk=128G; yes=0
case ${1:-} in install|create|fix|start|check|report|preview) cmd=$1; shift;; esac
while [ $# -gt 0 ]; do
  case $1 in
    --macos|--cpus|--memory|--disk) [ $# -ge 2 ] || die "$1 needs a value"
      case $1 in --macos) macos=$2;; --cpus) cpus=$2;; --memory) memory=$2;; --disk) disk=$2;; esac; shift;;
    --yes) yes=1;;
    -h|--help) sed -n '2,17p' "$0"; exit 0;;
    -*) die "unknown option: $1 (try --help)";;
    *) name=$1;;
  esac
  shift
done
case $name in *[!A-Za-z0-9_-]*|'') die "VM name: letters, digits, - and _ only";; esac
case $macos in sequoia|tahoe) ;; *) die "--macos must be sequoia or tahoe";; esac
[ -z "$cpus" ] || case $cpus in *[!0-9]*) die "--cpus takes a number";; esac
for v in $memory $disk; do [[ $v =~ ^[0-9]+G$ ]] || die "sizes look like 16G"; done
[ "${TC_TEST:-0}" = 1 ] || [ "$(id -u)" != 0 ] || die "run as your normal user, not root"

vmdir=${XDG_DATA_HOME:-$HOME/.local/share}/reims-ctl/vms/$name

# ---------------------------------------------------------------- look
hw=$(bash "$STAGE1" --report) || die "could not read the hardware"
get() { printf '%s\n' "$hw" | sed -n "s/^$1=//p" | head -1; }
model=$(get model); kernel=$(get kernel); avx2=$(get avx2)
threads=$(get threads); ram=$(get ram_gb)

kmaj=${kernel%%.*}; rest=${kernel#*.}; kmin=${rest%%[.-]*}
cores=$((threads / 2))
auto_cpus=$((cores - 2)); auto_cpus=$((auto_cpus / 2 * 2))
[ $auto_cpus -ge 4 ] || auto_cpus=4
[ $auto_cpus -le 12 ] || auto_cpus=12
auto_mem=$((ram / 4))
[ $auto_mem -ge 8 ] || auto_mem=8
[ $auto_mem -le 16 ] || auto_mem=16
cpus=${cpus:-$auto_cpus}; memory=${memory:-${auto_mem}G}

# The card with a monitor on it: its render node.
display_gpu=; display_node=
while read -r line; do
  case $line in gpu*" monitors=none"*) ;; gpu*)
    addr=${line#*=}; addr=${addr%% *}
    [ -n "$display_gpu" ] && continue
    display_gpu=$addr
    for r in "$SYS/bus/pci/devices/$addr"/drm/renderD*; do [ -e "$r" ] && display_node=${r##*/}; done;;
  esac
done <<<"$hw"

blockers=()
[ "$model" = MacPro6,1 ] || blockers+=("not a MacPro6,1 (found '${model:-unknown}')")
{ [ "$kmaj" -gt 7 ] || { [ "$kmaj" -eq 7 ] && [ "$kmin" -ge 2 ]; }; } 2>/dev/null \
  || blockers+=("kernel $kernel is too old: reims-vgpu needs 7.2 or newer on AMD cards (run stage 1)")
[ -w "$DEV/kvm" ] || blockers+=("$DEV/kvm is not usable by this user")
[ "${ram:-0}" -ge 12 ] || blockers+=("only ${ram:-0} GB of memory; we need at least 12")
[ "${threads:-0}" -ge 8 ] || blockers+=("fewer than 8 CPU threads")

warnings=()
[ -n "$display_gpu" ] || warnings+=("could not tell which card drives the monitor")
msrs=$(cat "$SYS/module/kvm/parameters/ignore_msrs" 2>/dev/null || echo unknown)
[ "$msrs" = Y ] || warnings+=("KVM ignore_msrs is $msrs; our working machine has it on. To match: echo 'options kvm ignore_msrs=1' | sudo tee /etc/modprobe.d/kvm.conf, then reboot")
[ "$macos" = sequoia ] || warnings+=("Tahoe: we got it installed once, but have used it far less than Sequoia")

plan() {
  say "BBB Ultimate Trash Can scripts - stage 2: virtual Mac (beta)"
  head_ "This machine"; printf '%s\n' "$hw"
  head_ "The virtual Mac it would make"
  say "name     $name"
  say "macOS    $macos (downloaded from Apple)"
  say "cpus     $cpus of $threads threads"
  say "memory   $memory of ${ram} GB"
  say "disk     $disk (grows as used)"
  if [ "$avx2" = no ]; then say "boot fix needed: this CPU has no AVX2 (adds Lilu + CryptexFixup, passes the real CPU through)"
  else say "boot fix not needed: this CPU has AVX2"; fi
  say "monitor  on ${display_gpu:-unknown} ${display_node:+($display_node)}"
  local w
  for w in ${warnings[@]+"${warnings[@]}"}; do say "WARNING: $w"; done
  for w in ${blockers[@]+"${blockers[@]}"}; do say "BLOCKED: $w"; done
}
need_ready() { [ ${#blockers[@]} -eq 0 ] || { plan; die "fix the BLOCKED lines first"; }; }
need_ctl() { command -v reims-ctl >/dev/null || die "reims-ctl not found: run '$0 install' first"; }
confirm() {
  [ $yes = 1 ] && return 0
  printf '\n%s [y/N] ' "$1"; read -r a || a=n
  case $a in y|Y|yes) ;; *) say "Stopped."; exit 0;; esac
}
running() {
  local pid; pid=$(cat "$vmdir/qemu.pid" 2>/dev/null) || return 1
  [ -n "$pid" ] && [ -d "$PROC/$pid" ]
}

fetch_kexts() {
  mkdir -p "$KEXT_CACHE"
  local k n v
  for k in Lilu:1.7.2 CryptexFixup:1.0.5; do
    n=${k%:*}; v=${k#*:}
    [ -f "$KEXT_CACHE/$n-$v-RELEASE.zip" ] && continue
    say "downloading $n $v (acidanthera, BSD licence)"
    curl -fsSL --proto '=https' -o "$KEXT_CACHE/$n.part" "https://github.com/acidanthera/$n/releases/download/$v/$n-$v-RELEASE.zip" \
      || die "download failed: $n"
    mv "$KEXT_CACHE/$n.part" "$KEXT_CACHE/$n-$v-RELEASE.zip"
  done
}
boot_fix() {
  if [ "$avx2" != no ]; then say "this CPU has AVX2: no boot fix applied"; return 0; fi
  running && die "$name is running: shut it down first"
  [ -f "$vmdir/opencore.qcow2" ] || die "no OpenCore image at $vmdir/opencore.qcow2"
  fetch_kexts
  python3 -I "$here/patch_opencore.py" "$vmdir/opencore.qcow2" "$KEXT_CACHE"
  reims-ctl set "$name" --extra-args "$CPU_ARGS"
}

case $cmd in
preview)
  plan; say; say "Nothing was changed. Next: $0 install, then $0 create";;
install)
  need_ready
  if command -v reims-ctl >/dev/null; then say "reims-ctl is already installed; leaving it alone."; exit 0; fi
  confirm "Clone reims-vgpu at $REIMS_COMMIT into $REIMS_DIR and run its installer? (builds QEMU; takes a while)"
  command -v git >/dev/null || die "git is required"
  [ -e "$REIMS_DIR" ] && die "$REIMS_DIR already exists; move it, or set REIMS_DIR"
  git clone "$REIMS_URL" "$REIMS_DIR"
  git -C "$REIMS_DIR" checkout -q -b trashcan-tested "$REIMS_COMMIT"
  "$REIMS_DIR/scripts/install-ctl.sh";;
create)
  need_ready; need_ctl; plan
  [ -e "$vmdir" ] && die "a VM named $name already exists"
  free=$(df -Pk "$HOME" | awk 'NR==2{printf "%d", $4/1048576}')
  [ "${TC_TEST:-0}" = 1 ] || [ "$free" -ge 90 ] || die "only $free GB free; keep at least 90"
  command -v mcopy >/dev/null && command -v qemu-img >/dev/null || die "install first: sudo pacman -S --needed mtools qemu-img"
  confirm "Create this VM?"
  if [ "$avx2" = no ]; then fetch_kexts; fi
  reims-ctl create "$name" --macos "$macos" --cpus "$cpus" --memory "$memory" --disk-size "$disk"
  boot_fix || die "VM made, but the boot fix failed. Run: $0 fix $name"
  say; say "Ready. Start it with: $0 start $name"
  say "In macOS Recovery: Disk Utility > erase the big blank disk (APFS), then Install. Allow a few hours."
  say "CAUTION: AVOID the Safari 27 update (turn off automatic installs), and do not sign in with your main Apple ID. See README.md.";;
fix)
  need_ctl; boot_fix;;
start)
  need_ready; need_ctl
  reims-ctl start "$name";;
check)
  running || die "$name is not running"
  pid=$(cat "$vmdir/qemu.pid")
  used=$(ls -l "$PROC/$pid/fd" 2>/dev/null | grep -oE 'renderD[0-9]+' | sort -u | tr '\n' ' ')
  say "VM is using: ${used:-no graphics card}"
  say "monitor is on: ${display_node:-unknown} (${display_gpu:-unknown})"
  case " $used" in
    *" $display_node "*) [ -n "$display_node" ] && say "OK: same card.";;
    *) say "Different card: it works, but every frame is copied across. 'reims-ctl gpus' and";
       say "'reims-ctl set $name --gpu ...' choose a card.";;
  esac;;
report)
  out=${TC_REPORT:-$HOME/trashcan-report.txt}
  ask() { printf '%s ' "$1" >&2; local a=; read -r a || a=; printf '%s' "${a:0:200}"; }
  {
    say "TRASHCAN REPORT stage2 v0.1 $(date -u +%Y-%m-%d)"
    printf '%s\n' "$hw" | grep -vE '^(distro|iommu)=' | sed -E 's/ subsystem=/ sub=/'
    say "ignore_msrs=$msrs"
    say "reims=$(git -C "$REIMS_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    say "vm: macos=$macos cpus=$cpus memory=$memory exists=$([ -d "$vmdir" ] && echo yes || echo no) running=$(running && echo yes || echo no)"
    say "reached (picker/recovery/installed/desktop): $(ask 'How far did it get? (picker/recovery/installed/desktop)')"
    say "notes: $(ask 'What went wrong or right? (one line)')"
  } > "$out.tmp"
  head -c 2000 "$out.tmp" > "$out"; rm -f "$out.tmp"
  say; cat "$out"; say
  say "Saved to $out. Nothing was sent. It holds no serial numbers, user names or network addresses"
  say "(read it first). To share it, paste it at https://builtbybots.show/feedback/";;
esac
