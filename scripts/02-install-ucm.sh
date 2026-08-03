#!/bin/bash
# Install the ALSA UCM profile for the sof-rt5682s-max card so PipeWire /
# WirePlumber expose real sinks and sources instead of "Dummy Output".
set -euo pipefail

die()  { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[ "$(id -u)" -eq 0 ] || die "must run as root"

REPO=$(cd "$(dirname "$0")/.." && pwd)
SRC="$REPO/ucm/sof-rt5682s-max"
DST=/usr/share/alsa/ucm2/conf.d/sof-rt5682s-max

[ -d "$SRC" ] || die "UCM source not found: $SRC"

if ! grep -q sofrt5682smax /proc/asound/cards 2>/dev/null; then
    echo "warning: card 'sof-rt5682s-max' is not present."
    echo "         Run scripts/01-install-firmware.sh first (and reboot)."
fi

# The profile is composed from stock alsa-ucm-conf codec snippets; without them
# it will not parse.
for f in /usr/share/alsa/ucm2/codecs/rt5682s/headset.conf \
         /usr/share/alsa/ucm2/codecs/rt5682s/init.conf \
         /usr/share/alsa/ucm2/codecs/max98357a/speaker.conf; do
    [ -f "$f" ] || die "missing $f — install/update the 'alsa-ucm-conf' package"
done

info "installing UCM profile to $DST"
install -d -m 0755 "$DST"
install -m 0644 "$SRC/sof-rt5682s-max.conf" "$DST/sof-rt5682s-max.conf"
install -m 0644 "$SRC/HiFi.conf"            "$DST/HiFi.conf"
ls -la "$DST"

if command -v alsaucm >/dev/null; then
    info "parse check"
    alsaucm -c sof-rt5682s-max set _verb HiFi list _devices || \
        die "UCM profile failed to parse"
fi

cat <<'EOF'

UCM installed. Restart the audio stack as your normal user (not root):

    systemctl --user restart wireplumber pipewire pipewire-pulse

Then check that a real sink appeared:

    wpctl status

Note: this lives in /usr/share/alsa/ucm2 and can be overwritten by an
alsa-ucm-conf package update. If sound reverts to "Dummy Output" after an
update, re-run this script.

Next: scripts/03-install-amp-fix.sh
EOF
