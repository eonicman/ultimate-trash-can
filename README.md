# Ultimate Trash Can scripts (BETA, not yet published)

For the 2013 Mac Pro (MacPro6,1). Stage 1 gets it running the latest CachyOS.
Stage 2 makes a hardware-aware virtual Mac. Later stages (not written yet): Android, Amiga and Windows.

## Before you start
- **Back up.** Installing can erase the whole drive.
- If you will remove macOS, install all of Apple's updates first. Firmware updates come through macOS.
- Use a wired network if you can. The built-in Wi-Fi needs a driver that stage 1 installs.
- You need a USB stick of 8 GB or more.

## 1. Get a genuine CachyOS ISO (on macOS or Linux, needs curl and gpg)
    ./cachyos/get-iso.sh --check    # which release is current
    ./cachyos/get-iso.sh            # download (about 3.2 GB) and verify
It checks the SHA-256 and the CachyOS signature. It never writes to a disk.

## 2. Write the USB stick and install
- Write the ISO with balenaEtcher or a similar tool. Check twice that you picked the USB stick.
- Restart the Mac holding **Option**, and pick the USB stick.
- Run the CachyOS installer. This CPU has no AVX2, so it will not use the x86-64-v3 packages.

## 3. Finish the setup
    ./cachyos/trashcan-cachyos.sh                 # preview, changes nothing
    sudo ./cachyos/trashcan-cachyos.sh --apply    # do it, then reboot

| Step | What it does | Skip with |
|---|---|---|
| update | full system update | `--skip update` |
| graphics | Vulkan for the FirePro cards | `--skip graphics` |
| wifi | Broadcom BCM4360 driver and kernel headers | `--skip wifi` |
| sleep | turns off suspend and hibernate (undo command is shown) | `--skip sleep` |

Left alone on purpose:
- **Boot loader:** never edited. Kernel 6.19 and newer already uses `amdgpu` for these cards.
- **Audio:** the kernel already recognises this model.
- **Fan:** the Mac's own controller runs it.

## 4. Stage 2: the virtual Mac
Runs macOS on [reims-vgpu](https://github.com/steelbrain/reims-vgpu) by steelbrain, which supplies the
virtual GPU and does the hard part. Run as your normal user.

    ./macos/trashcan-mac.sh              # preview, changes nothing
    ./macos/trashcan-mac.sh install      # fetch and build reims-vgpu at the commit we use (needs git)
    sudo pacman -S --needed mtools qemu-img
    ./macos/trashcan-mac.sh create       # make the VM and apply the boot fix
    ./macos/trashcan-mac.sh start        # from your desktop session
    ./macos/trashcan-mac.sh check        # is it using the card your monitor is on?

In macOS Recovery, open Disk Utility, erase the large blank disk as APFS, then reinstall macOS.

What "hardware-aware" means here:
- CPU and memory are sized from your machine (`--cpus`, `--memory` override).
- Requires Linux 7.2 or newer: upstream warns older kernels can corrupt memory with AMD cards.
- This CPU has no AVX2, so the boot image gets [Lilu](https://github.com/acidanthera/Lilu) and
  [CryptexFixup](https://github.com/acidanthera/CryptexFixup) (official releases, checksums pinned) and
  the real CPU is passed through. If `reims-ctl` ever remakes the boot image, run `fix` again.
- It reports which card drives the monitor.

macOS comes straight from Apple; nothing of Apple's is included. Read Apple's macOS licence first: it
limits when macOS may run in a virtual machine, and you are responsible for following it.

## Tell us how it went
    ./macos/trashcan-mac.sh report
It asks two questions and writes `~/trashcan-report.txt` (hardware and versions; no serial numbers,
user names or network addresses). Nothing is sent. Read it, then paste it at
https://builtbybots.show/feedback/ . Failures are as useful as successes.

## What has been tested
| Test | Result |
|---|---|
| `get-iso.sh` on Linux: real download of release 261123 | verified |
| Same ISO altered by one byte, checksum forged to match | rejected |
| Stage 1 against a simulated machine (`tests/run.sh`) | 23 checks pass |
| Stage 1 preview on our working Mac Pro (dual D700, CachyOS) | correct |
| Stage 1 `--apply` on a real or freshly installed Mac Pro | **not tested** |
| `get-iso.sh` on macOS | **not tested** |
| D300 / D500 graphics cards | **not tested** |
| Stage 2 sizing and safety checks (`tests/run-mac.sh`) | 22 checks pass |
| Stage 2 boot fix on a copy of an untouched boot image | matches our working VM |
| Stage 2 `create` + `start` of a new VM on our Mac Pro (no window) | reached Sequoia Recovery |
| Stage 2 full macOS install from a script-made VM | **not tested** (our working VM was installed by hand with the same boot fix) |
| Stage 2 `install` (building reims-vgpu on a clean system) | **not tested** |
| Tahoe through the script | **not tested** |

## Known issue
Our Mac Pro once froze completely with `amdgpu` ring timeouts under desktop load. We have no fix to offer.
Check `journalctl -k -b -1` after an unexpected freeze.

## Hardware report (used by stage 2)
    ./cachyos/trashcan-cachyos.sh --report
Lists CPU, memory, IOMMU state, and each graphics card with its slot, subsystem ID and connected monitor.
This matters for the virtual Mac: both cards share one device ID, so choosing a card by that ID alone
grabs both and leaves a black screen. Select by subsystem ID or slot.
