#!/bin/bash
# Extract the AMD Renoir SOF DSP firmware (sof-rn.ri) from a ChromeOS recovery
# image and install it where the kernel looks for it.
#
# The blob is Google/AMD proprietary and cannot be redistributed, so it is
# fetched from Google's servers onto your own device.
#
# Usage:
#   sudo ./01-install-firmware.sh                 # download the image (~2 GB)
#   sudo ./01-install-firmware.sh --image FILE    # reuse an already-downloaded
#                                                 # recovery .bin (not the .zip)
#   WORKDIR=/path ./01-install-firmware.sh        # override scratch location
set -euo pipefail

WORKDIR="${WORKDIR:-/var/tmp/guybrush-audio}"
IMAGE=""
KNOWN_SHA=85b35d75fbe597e89870689d214472868e1b7c774d550488994a1302196ad511

while [ $# -gt 0 ]; do
    case "$1" in
        --image) IMAGE="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 1 ;;
    esac
done

die()  { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[ "$(id -u)" -eq 0 ] || die "must run as root (installs into /lib/firmware)"

# --- sanity checks ----------------------------------------------------------

FAMILY=$(cat /sys/class/dmi/id/product_family 2>/dev/null || true)
if [ "$FAMILY" != "Google_Guybrush" ]; then
    echo "warning: product_family is '$FAMILY', expected 'Google_Guybrush'."
    echo "         This firmware is for AMD Cezanne guybrush boards."
    read -r -p "Continue anyway? [y/N] " a
    [ "$a" = y ] || [ "$a" = Y ] || exit 1
fi

for t in curl 7z debugfs sha256sum; do
    command -v "$t" >/dev/null || die "missing '$t' (install p7zip-full, e2fsprogs, curl)"
done

mkdir -p "$WORKDIR"
cd "$WORKDIR"

# --- obtain the recovery image ---------------------------------------------

if [ -z "$IMAGE" ]; then
    info "looking up the current guybrush recovery image"
    URL=$(curl -sL --max-time 120 https://dl.google.com/dl/edgedl/chromeos/recovery/recovery.json \
        | python3 -c '
import json,sys
for e in json.load(sys.stdin):
    if "guybrush" in e.get("file","").lower():
        print(e["url"]); break
')
    [ -n "$URL" ] || die "could not find a guybrush recovery image in recovery.json"
    info "$URL"

    ZIP="$WORKDIR/$(basename "$URL")"
    info "downloading (~2 GB, resumable)"
    curl -L -C - --retry 3 --retry-delay 5 -o "$ZIP" "$URL"

    info "unzipping (~4 GB)"
    unzip -o -q "$ZIP"
    IMAGE=$(ls -1 "$WORKDIR"/*.bin | head -1)
fi

[ -f "$IMAGE" ] || die "recovery image not found: $IMAGE"
info "using image: $IMAGE"

# --- pull ROOT-A out and read the files from it -----------------------------
# 7z understands the GPT, debugfs reads the ext2 rootfs. No loop mount, no root
# filesystem juggling.

info "extracting ROOT-A partition"
7z x -y "$IMAGE" 2.ROOT-A.img >/dev/null || die "failed to extract ROOT-A"

info "reading firmware out of the ChromeOS rootfs"
mkdir -p extracted
for f in \
    "/lib/firmware/amd/sof/community/sof-rn.ri:sof-rn.ri" \
    "/lib/firmware/amd/sof/community/sof-rn.ldc:sof-rn.ldc" \
    "/lib/firmware/amd/sof-tplg/sof-acp.tplg:sof-acp.tplg"
do
    src="${f%%:*}"; dst="${f##*:}"
    debugfs -R "dump $src extracted/$dst" 2.ROOT-A.img 2>/dev/null || true
    [ -s "extracted/$dst" ] || die "could not extract $src from the image"
done

GOT=$(sha256sum extracted/sof-rn.ri | cut -d' ' -f1)
if [ "$GOT" = "$KNOWN_SHA" ]; then
    info "sof-rn.ri checksum matches the known-good build"
else
    echo "note: sof-rn.ri sha256 is $GOT"
    echo "      (reference build is $KNOWN_SHA — a newer ChromeOS release will differ)"
fi

# --- install ----------------------------------------------------------------

info "installing firmware"
install -d -m 0755 /lib/firmware/amd/sof/community /lib/firmware/amd/sof-tplg
install -m 0644 extracted/sof-rn.ri  /lib/firmware/amd/sof/community/sof-rn.ri
install -m 0644 extracted/sof-rn.ldc /lib/firmware/amd/sof/community/sof-rn.ldc
install -m 0644 extracted/sof-acp.tplg /lib/firmware/amd/sof-tplg/sof-acp.tplg

# ChromeOS points both topology names at sof-acp.tplg; the kernel asks for the
# first of these depending on which speaker amp the machine driver matched.
ln -sf sof-acp.tplg /lib/firmware/amd/sof-tplg/sof-rn-rt5682-max98360.tplg
ln -sf sof-acp.tplg /lib/firmware/amd/sof-tplg/sof-rn-rt5682-rt1019.tplg

ls -la /lib/firmware/amd/sof/community/ /lib/firmware/amd/sof-tplg/

cat <<EOF

Firmware installed. Reload the driver or reboot, then check:

    cat /proc/asound/cards          # expect 'sof-rt5682s-max'
    journalctl -k -b | grep -i 'Firmware info'

Scratch files are in $WORKDIR (safe to delete, ~9 GB).
Next: scripts/02-install-ucm.sh
EOF
