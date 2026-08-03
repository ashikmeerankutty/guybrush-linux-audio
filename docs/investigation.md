# Investigation log

How the three problems were identified, including the dead ends. Written up
because the useful part isn't the fix, it's knowing which layer to suspect —
the symptoms of all three look identical from the desktop ("no sound").

## Layer 1 — is there a card at all?

```sh
cat /proc/asound/cards          # only HDA-Intel (HDMI from the GPU)
aplay -l                        # HDMI devices only
lspci -nnk | grep -A3 -i audio  # 04:00.5 ACP, driver snd_sof_amd_renoir bound
journalctl -k -b | grep -i sof
```

The kernel log named the exact missing file and the exit code:

```
SOF firmware and/or topology file not found.
 Firmware file: amd/sof/community/sof-rn.ri
 error: sof_probe_work failed err: -2      <- -ENOENT
```

The driver bound fine; the codecs (`rt5682s`, `max98357a`) had probed; the ACPI
IDs `RTL5682` and `MX98360A` were both present. Only the DSP blob was missing.

### Ruling out the packaged sources

The kernel's own error text suggests `sof-firmware` / sof-bin, and both are
wrong for AMD:

```sh
dpkg -L linux-firmware | grep -ci sof            # 9, all MediaTek
dpkg -L firmware-sof-signed | grep -ci amd       # 0, Intel only
curl -s .../linux-firmware/-/raw/main/WHENCE | grep -i sof   # MediaTek + Qualcomm
curl -sI .../linux-firmware/-/raw/main/amd/sof/community/sof-rn.ri   # 404
```

sof-bin's repo tree has no AMD blobs at all — but it *does* ship the AMD
topology files. Installing sof-bin therefore gets you a correct
`sof-rn-rt5682-max98360.tplg` and no firmware, which looks like progress and
isn't.

Nor could the DSP be avoided. `sound/soc/amd/acp-config.c` hardcodes the choice:

```c
{ .flags = FLAG_AMD_SOF, .device = ACP_PCI_DEV_ID,
  .dmi_table = { { .matches = { DMI_MATCH(DMI_SYS_VENDOR, "Google") } } } },
```

Any `Google` system gets `FLAG_AMD_SOF`, and `snd_acp_pci` (the legacy non-DSP
path) refuses to bind unless the flag is `FLAG_AMD_LEGACY`.

That leaves the ChromeOS recovery image, where the blob lives at the exact path
the kernel wants. `recovery.json` maps HWID `NIPPERKIN-HBOM*` to the guybrush
image.

### Extracting without root

7-Zip reads GPT and ext, and `debugfs` reads an ext2 image as a plain file, so
no loop device or mount is needed:

```sh
7z l image.bin                                  # partition table
7z x image.bin 2.ROOT-A.img                     # 2.9 GB rootfs
debugfs -R "ls -l /lib/firmware/amd/sof/community" 2.ROOT-A.img
debugfs -R "dump /lib/firmware/amd/sof/community/sof-rn.ri out.ri" 2.ROOT-A.img
```

The image also turned out to contain ChromeOS's own audio configuration for
this board, which answered later questions authoritatively:

* `/etc/cras/nipperkin/sof-rt5682s-max.card_settings` — confirms ChromeOS uses
  the *same card name* we get upstream
* `/usr/share/alsa/ucm/sof-rt5682s-max.1mic/HiFi.conf` — ChromeOS's own UCM,
  including the exact mixer sequences

## Layer 2 — card exists, PipeWire shows Dummy Output

Raw ALSA worked immediately:

```sh
amixer -c 1 cset name='Spk Switch' on
speaker-test -D hw:1,0 -c 2 -t sine     # no errors, DMA running
```

but `wpctl status` still showed `Dummy Output`. Restarting WirePlumber didn't
help, which pointed at UCM rather than a race: with no profile for the card
name, WirePlumber can't build a device profile.

UCM directories are keyed on the card name truncated to 15 chars. Ours is
`sof-rt5682s-max` — exactly 15. The community repo's `sof-rt5682s-rt1` is the
same name truncated for the RT1019 variant, which confirmed the convention.

The profile was validated before installing anything system-wide:

```sh
cp -r /usr/share/alsa/ucm2 ucm2-test
mkdir ucm2-test/conf.d/sof-rt5682s-max && cp *.conf ucm2-test/conf.d/sof-rt5682s-max/
ALSA_CONFIG_UCM2=$PWD/ucm2-test alsaucm -c sof-rt5682s-max set _verb HiFi list _devices
```

## Layer 3 — everything correct, speakers still silent

This was the hard one, because every layer reported success:

```sh
pactl list sinks        # not muted, Active Port: [Out] Speaker
amixer -c1 cget name='Spk Switch'          # on
cat /proc/asound/card1/pcm0p/sub0/status   # RUNNING, hw_ptr advancing
```

### The bisect that mattered

**Plugging in headphones.** They worked. Same PCM, same DSP, same topology, same
I2S bus — so clocking, firmware and topology were all fine, and the fault had to
be in the speaker amp path alone. That single test eliminated most of the
hypothesis space (TDM quirks, topology mismatch, clock master config) at zero
cost.

### Following the amp

coreboot documents the enable line for this exact board:

```
# src/mainboard/google/guybrush/variants/nipperkin/overridetree.cb
register "sdmode_gpio" = "ACPI_GPIO_OUTPUT_ACTIVE_HIGH(GPIO_70)"
```

Reading it (`/sys/kernel/debug/gpio`, AMD pinctrl prints raw registers — bit 23
is OUTPUT_ENABLE, bit 22 OUTPUT_VALUE, bit 16 PIN_STS):

```
#70  ... output ↓ ... 0x840000     idle
#70  ... output ↓ ... 0x840000     during playback   <- never asserted
```

A false lead first: diffing the whole GPIO dump across one `Spk Switch` toggle
showed pin #131 changing. Repeating the toggle three times showed it reading
identically in both states — a floating input, not our signal. **Sample
repeatedly before believing a diff.**

Then, distinguishing "driver never acquired the GPIO" from "driver has it but
never asserts it":

```sh
echo 582 > /sys/class/gpio/export      # 512 (chip base) + 70
# -> EBUSY
```

`EBUSY` means the driver *does* hold the line, so ACPI and the `_DSD` mapping
are fine. The driver simply never sets it.

### Why it's never set

```sh
cat "/sys/kernel/debug/asoc/sof-rt5682s-max/0000:04:00.5/dapm/ACPSP0.OUT"
# ACPSP0.OUT: On   stream acp-headset-codec active
#   out "static" "HiFi Playback" "MX98360A:00"
#   out "static" "AIF1 Playback" "i2c-RTL5682:00"

cat "/sys/kernel/debug/asoc/sof-rt5682s-max/MX98360A:00/dapm/HiFi Playback"
# HiFi Playback: On   stream HiFi Playback inactive     <- the tell
```

The amp is wired into the DAPM graph and powered, but its backend stream is
inactive. `max98357a` only asserts `SD_MODE` from `max98357a_daiops_trigger()`,
which requires that backend to be triggered.

The cause is in `acp-mach-common.c`: on Renoir *only*, the amp backend is built
on the same `sof_sp` CPU DAI as the headset backend, where every other ACP
revision gets `sof_sp_virtual`. Two backends on one DAI, only the first goes
active.

Confirmed still present in `torvalds/linux` master, so it is not a
distro-kernel-age problem.

## Notes for whoever hits this next

* The three problems are sequential — you can't see problem 3 until 1 and 2 are
  fixed, and each one presents as "no sound".
* `journalctl -k -b | grep -i sof` answers problem 1 outright.
* `wpctl status` showing `Dummy Output` while `speaker-test -D hw:X,0` works is
  the signature of problem 2.
* Headphones working while speakers don't is the signature of problem 3, and
  `/sys/kernel/debug/gpio` line 70 is the objective confirmation.
* The ChromeOS recovery image is the reference for this hardware — CRAS configs,
  UCM and firmware for the exact board are all in it.
