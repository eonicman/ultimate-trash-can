#!/usr/bin/env bash
# get-iso.sh - download the latest CachyOS desktop ISO and prove it is genuine.
# Runs on macOS or Linux. It never writes to a USB stick or a disk.
#
#   ./get-iso.sh --check          show which ISO is current, download nothing
#   ./get-iso.sh [folder]         download + verify into folder (default ~/Downloads/cachyos-iso)
set -euo pipefail

MIRROR=https://mirror.cachyos.org/ISO/desktop
FILES=https://iso.cachyos.org/desktop
# CachyOS <admin@cachyos.org>
KEY_FPR=882DCFE48E2051D48E2562ABF3B607488DB35A47

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

check_only=0
if [ "${1:-}" = "--check" ]; then check_only=1; shift; fi
case "${1:-}" in -h|--help) sed -n '2,7p' "$0"; exit 0;; -*) die "unknown option $1";; esac
dest=${1:-$HOME/Downloads/cachyos-iso}

command -v curl >/dev/null || die "curl is required"
listing=$(curl -fsSL --proto '=https' "$MIRROR/") || die "cannot reach $MIRROR"
ver=$(printf '%s' "$listing" | grep -oE 'href="[0-9]{6}/"' | grep -oE '[0-9]{6}' | sort -n | tail -1) || true
[ -n "$ver" ] || die "no release found in the mirror listing"
iso=cachyos-desktop-linux-$ver.iso
echo "Latest CachyOS desktop release: $ver ($iso)"
[ "$check_only" = 1 ] && exit 0

command -v gpg >/dev/null || die "gpg is required to check the signature (macOS: install GnuPG first)"
mkdir -p "$dest"; cd "$dest"
for f in "$iso.sha256" "$iso.sig"; do
  curl -fSL --proto '=https' -o "$f" "$FILES/$ver/$f" || die "download failed: $f"
done
if [ ! -f "$iso" ]; then
  curl -fL --proto '=https' -C - -o "$iso.part" "$FILES/$ver/$iso" || die "download failed (run again to resume)"
  mv "$iso.part" "$iso"
fi

echo "Checking SHA-256..."
want=$(awk 'NR==1{print $1}' "$iso.sha256")
if command -v sha256sum >/dev/null; then got=$(sha256sum "$iso" | awk '{print $1}')
else got=$(shasum -a 256 "$iso" | awk '{print $1}'); fi
[ "$want" = "$got" ] || die "SHA-256 mismatch. Delete $dest/$iso and download again."

echo "Checking the CachyOS signature..."
gh=$(mktemp -d); trap 'rm -rf "$gh"' EXIT; chmod 700 "$gh"
gpg --homedir "$gh" --quiet --keyserver hkps://keys.openpgp.org --recv-keys "$KEY_FPR" 2>/dev/null \
  || gpg --homedir "$gh" --quiet --keyserver hkps://keyserver.ubuntu.com --recv-keys "$KEY_FPR" \
  || die "could not fetch the CachyOS signing key"
status=$(gpg --homedir "$gh" --status-fd 1 --verify "$iso.sig" "$iso" 2>/dev/null) \
  || die "BAD signature. Do not use this ISO."
# VALIDSIG's last field is the primary key fingerprint.
printf '%s\n' "$status" | awk -v k="$KEY_FPR" '$2=="VALIDSIG" && $NF==k {ok=1} END{exit !ok}' \
  || die "signed by an unexpected key. Do not use this ISO."

echo
echo "VERIFIED: $dest/$iso"
echo "Next: write it to a USB stick (see README.md). This script does not touch any disk."
