#!/bin/bash
# Build and install the patched snd-soc-max98357a as a DKMS module, so the
# speaker amp's SD_MODE GPIO is actually asserted (see README problem 3).
#
# DKMS rebuilds it automatically on kernel updates.
set -euo pipefail

die()  { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[ "$(id -u)" -eq 0 ] || die "must run as root"

REPO=$(cd "$(dirname "$0")/.." && pwd)
NAME=snd-soc-max98357a-guybrush
VER=1.0
SRCDIR=/usr/src/$NAME-$VER
KV=$(uname -r)

for t in dkms make gcc; do
    command -v "$t" >/dev/null || die "missing '$t' (install dkms build-essential)"
done
[ -d "/lib/modules/$KV/build" ] || die "missing kernel headers for $KV (install linux-headers-$KV)"

# Secure Boot would reject an unsigned out-of-tree module.
if command -v mokutil >/dev/null && mokutil --sb-state 2>/dev/null | grep -qi enabled; then
    cat >&2 <<'EOF'
warning: Secure Boot is enabled. DKMS modules must be signed and the key
         enrolled in MOK, or the module will not load. See your distro's
         documentation for DKMS module signing.
EOF
fi

info "installing sources to $SRCDIR"
rm -rf "$SRCDIR"
install -d -m 0755 "$SRCDIR"
install -m 0644 "$REPO/dkms/max98357a.c" "$SRCDIR/max98357a.c"
install -m 0644 "$REPO/dkms/Makefile"    "$SRCDIR/Makefile"
install -m 0644 "$REPO/dkms/dkms.conf"   "$SRCDIR/dkms.conf"

# Remove any previous build of this module.
if dkms status -m "$NAME" 2>/dev/null | grep -q .; then
    info "removing previous DKMS build"
    dkms remove -m "$NAME" -v "$VER" --all || true
fi

# A hand-built copy in updates/ would shadow (or be shadowed by) the DKMS one in
# updates/dkms/ — depmod's preference between them is not something to rely on.
if [ -f "/lib/modules/$KV/updates/snd-soc-max98357a.ko" ]; then
    info "removing manually installed copy from updates/"
    rm -f "/lib/modules/$KV/updates/snd-soc-max98357a.ko"
fi

info "dkms add / build / install"
dkms add     -m "$NAME" -v "$VER"
dkms build   -m "$NAME" -v "$VER"
dkms install -m "$NAME" -v "$VER" --force

dkms status -m "$NAME"
depmod -a

info "module that will now load:"
modinfo -n snd_soc_max98357a

cat <<'EOF'

Installed. A REBOOT is required: the running module is pinned by the live sound
card and cannot be hot-swapped.

After rebooting, confirm the patched module is the one loaded:

    diff <(modinfo -F srcversion snd_soc_max98357a) \
         <(cat /sys/module/snd_soc_max98357a/srcversion) && echo "patched module live"

and that the amp enable line rises during playback (needs root):

    sudo grep '^#70' /sys/kernel/debug/gpio     # expect: output ^  0xc40000

To uninstall:

    sudo dkms remove -m snd-soc-max98357a-guybrush -v 1.0 --all
    sudo rm -f /lib/modules/$(uname -r)/updates/snd-soc-max98357a.ko
    sudo depmod -a && sudo reboot
EOF
