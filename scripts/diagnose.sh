#!/bin/bash
# Report the state of all three fixes. Runs as a normal user; a few checks need
# root and are skipped (with a note) if unavailable.
# Also useful for attaching to a bug report.

ok()   { printf '  \033[32mOK\033[0m    %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; }
note() { printf '  --    %s\n' "$*"; }

echo "== system"
for f in sys_vendor product_name product_family product_version bios_version; do
    printf '  %-16s %s\n' "$f" "$(cat /sys/class/dmi/id/$f 2>/dev/null)"
done
printf '  %-16s %s\n' kernel "$(uname -r)"
printf '  %-16s %s\n' distro "$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")"

echo
echo "== 1. SOF DSP firmware"
if [ -f /lib/firmware/amd/sof/community/sof-rn.ri ]; then
    ok "sof-rn.ri present ($(stat -c%s /lib/firmware/amd/sof/community/sof-rn.ri) bytes)"
    note "sha256 $(sha256sum /lib/firmware/amd/sof/community/sof-rn.ri | cut -d' ' -f1)"
else
    bad "sof-rn.ri MISSING -> run scripts/01-install-firmware.sh"
fi
if [ -e /lib/firmware/amd/sof-tplg/sof-rn-rt5682-max98360.tplg ]; then
    ok "topology present"
else
    bad "topology MISSING"
fi
journalctl -k -b 2>/dev/null | grep -m2 -iE "snd_sof_amd_renoir.*(Firmware info|sof_probe_work)" \
    | sed 's/^/  /' || true

echo
echo "== 2. sound card and UCM"
if grep -q sofrt5682smax /proc/asound/cards 2>/dev/null; then
    ok "card present: $(grep sofrt5682smax /proc/asound/cards | head -1 | sed 's/^ *//')"
else
    bad "card sof-rt5682s-max NOT present"
fi
if [ -d /usr/share/alsa/ucm2/conf.d/sof-rt5682s-max ]; then
    ok "UCM profile installed"
else
    bad "UCM profile MISSING -> run scripts/02-install-ucm.sh"
fi
if command -v wpctl >/dev/null; then
    if wpctl status 2>/dev/null | grep -q "Dummy Output"; then
        bad "PipeWire still shows Dummy Output"
    else
        ok "PipeWire sink: $(wpctl status 2>/dev/null | sed -n '/Sinks:/,/^ *$/p' | sed -n '2p' | sed 's/^ *[│├─*0-9. ]*//')"
    fi
fi
command -v pactl >/dev/null && \
    note "$(pactl list sinks 2>/dev/null | grep -m1 'Active Port')"

echo
echo "== 3. speaker amp fix"
ONDISK=$(modinfo -F srcversion snd_soc_max98357a 2>/dev/null)
LOADED=$(cat /sys/module/snd_soc_max98357a/srcversion 2>/dev/null)
MODPATH=$(modinfo -n snd_soc_max98357a 2>/dev/null)
note "module: $MODPATH"
if [ -n "$ONDISK" ] && [ "$ONDISK" = "$LOADED" ] && [[ "$MODPATH" == */updates/* ]]; then
    ok "patched module is loaded ($LOADED)"
elif [[ "$MODPATH" == */updates/* ]]; then
    bad "patched module installed but NOT loaded (reboot needed): disk=$ONDISK loaded=$LOADED"
else
    bad "stock module in use -> run scripts/03-install-amp-fix.sh"
fi
command -v dkms >/dev/null && note "dkms: $(dkms status -m snd-soc-max98357a-guybrush 2>/dev/null || echo 'not registered')"

echo
echo "== amp enable GPIO (coreboot GPIO_70 = MAX98360A SD_MODE)"
if [ -r /sys/kernel/debug/gpio ]; then
    LINE=$(grep '^#70	' /sys/kernel/debug/gpio)
    echo "  idle:  $LINE"
    case "$LINE" in
        *"output ↑"*) ok "asserted" ;;
        *) note "low at idle — expected; check again during playback:" ;;
    esac
    echo "         speaker-test -D hw:1,0 -c2 -t sine & sleep 2; grep '^#70' /sys/kernel/debug/gpio"
else
    note "need root to read /sys/kernel/debug/gpio (re-run with sudo)"
fi
