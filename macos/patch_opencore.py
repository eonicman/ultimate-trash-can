#!/usr/bin/env python3
"""Let a reims-ctl macOS VM boot on a CPU without AVX2 (the 2013 Mac Pro's).

Edits the VM's OpenCore image: adds Lilu and CryptexFixup in front of the other
kernel extensions and clears the CPUID spoof. The first original is kept as
<image>.orig. Safe to run twice. The VM must be shut down.

usage: patch_opencore.py <opencore.qcow2> <folder with the two release zips>
"""
import hashlib, os, plistlib, shutil, struct, subprocess, sys, tempfile, uuid, zipfile

# Official acidanthera releases; these are the ones in our working VM.
KEXTS = [
    ("Lilu", "1.7.2", "53967d7dcfaab01023a33df2e969a89522f13d6654a6a56ac4711b62dabf3ab8"),
    ("CryptexFixup", "1.0.5", "25041d94a0fe9a0261caf0ba89b36dfcb21682bf3c697a34bcaddc839576ab30"),
]
ESP = uuid.UUID("c12a7328-f81f-11d2-ba4b-00a0c93ec93b")


def die(msg):
    sys.exit("ERROR: " + msg)


def run(*cmd, env=None):
    p = subprocess.run(cmd, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    if p.returncode:
        die("%s failed: %s" % (cmd[0], p.stderr.strip()[-400:]))


def esp_offset(raw):
    """Byte offset of the EFI system partition, read from the GPT."""
    with open(raw, "rb") as f:
        f.seek(512)
        head = f.read(92)
        if head[:8] != b"EFI PART":
            die("no GPT found in the OpenCore image")
        lba, count, size = struct.unpack_from("<QII", head, 72)
        f.seek(lba * 512)
        for _ in range(min(count, 128)):
            entry = f.read(size)
            if uuid.UUID(bytes_le=entry[:16]) == ESP:
                return struct.unpack_from("<Q", entry, 32)[0] * 512
    die("no EFI system partition in the OpenCore image")


def unpack_kext(zips, name, version, want, out):
    path = os.path.join(zips, "%s-%s-RELEASE.zip" % (name, version))
    if not os.path.isfile(path):
        die("missing " + path)
    with open(path, "rb") as f:
        got = hashlib.sha256(f.read()).hexdigest()
    if got != want:
        die("checksum mismatch for %s. Delete it and download again." % path)
    prefix = name + ".kext/"
    with zipfile.ZipFile(path) as z:
        members = [m for m in z.namelist() if m.startswith(prefix) and ".." not in m.split("/")]
        if not members:
            die("%s does not contain %s" % (path, prefix))
        z.extractall(out, members)


def patch_config(config):
    """Change the config dictionary in place."""
    add = config["Kernel"]["Add"]
    names = [n for n, _, _ in KEXTS]
    bundles = [n + ".kext" for n in names]
    add[:] = [{"Arch": "x86_64", "BundlePath": n + ".kext", "Comment": "", "Enabled": True,
               "ExecutablePath": "Contents/MacOS/" + n, "MaxKernel": "", "MinKernel": "",
               "PlistPath": "Contents/Info.plist"} for n in names] + \
             [e for e in add if e["BundlePath"] not in bundles]
    emulate = config["Kernel"]["Emulate"]
    emulate["Cpuid1Data"] = bytes(16)
    emulate["Cpuid1Mask"] = bytes(16)


def main():
    if len(sys.argv) != 3:
        die(__doc__)
    image, zips = (os.path.abspath(a) for a in sys.argv[1:])
    for tool in ("qemu-img", "mcopy"):
        if not shutil.which(tool):
            die(tool + " not found (sudo pacman -S --needed qemu-img mtools)")
    if not os.path.isfile(image):
        die("no such image: " + image)
    # Work beside the image so the final rename stays on one file system.
    with tempfile.TemporaryDirectory(dir=os.path.dirname(image)) as work:
        raw = os.path.join(work, "oc.raw")
        run("qemu-img", "convert", "-O", "raw", image, raw)
        rc = os.path.join(work, "mtoolsrc")
        with open(rc, "w") as f:
            f.write('drive x: file="%s" offset=%d\n' % (raw, esp_offset(raw)))
        env = dict(os.environ, MTOOLSRC=rc)
        plist = os.path.join(work, "config.plist")
        run("mcopy", "-n", "x:/EFI/OC/config.plist", plist, env=env)
        with open(plist, "rb") as f:
            config = plistlib.load(f)
        patch_config(config)
        with open(plist, "wb") as f:
            plistlib.dump(config, f, sort_keys=False)
        unpacked = os.path.join(work, "kexts")
        os.mkdir(unpacked)
        for name, version, want in KEXTS:
            unpack_kext(zips, name, version, want, unpacked)
            run("mcopy", "-s", "-o", "-D", "o", os.path.join(unpacked, name + ".kext"),
                "x:/EFI/OC/Kexts/", env=env)
        run("mcopy", "-o", plist, "x:/EFI/OC/config.plist", env=env)
        # Read back before replacing anything.
        check = os.path.join(work, "check.plist")
        run("mcopy", "-n", "x:/EFI/OC/config.plist", check, env=env)
        with open(check, "rb") as f:
            if plistlib.load(f) != config:
                die("read-back of config.plist did not match; image left unchanged")
        new = os.path.join(work, "new.qcow2")
        run("qemu-img", "convert", "-O", "qcow2", raw, new)
        if not os.path.exists(image + ".orig"):
            shutil.copy2(image, image + ".orig")
        os.replace(new, image)
    print("patched: %s (original kept as %s.orig)" % (image, os.path.basename(image)))


if __name__ == "__main__":
    main()
