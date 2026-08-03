# Linux audio on AMD Cezanne "guybrush" Chromebooks

Getting **speakers, headphones and microphones** working on Google `guybrush`
baseboard Chromebooks (AMD Cezanne / Renoir ACP) running a normal Linux distro
via MrChromebox firmware.

Verified on:

| | |
|---|---|
| Device | HP Elite c645 G2 Chromebook (`NIPPERKIN`) |
| Board | `Google_Guybrush` / `Nipperkin` rev4 |
| Firmware | MrChromebox-2606.1 |
| Distro | Linux Mint 22.3 (Ubuntu 24.04 base) |
| Kernel | 6.14.0-37-generic |
| Audio HW | AMD ACP3x (Renoir) + RT5682S headset codec + MAX98360A speaker amp |

Other guybrush variants (`dewatt` / Acer Chromebook Spin 514, `guybrush360`)
use the same audio hardware and should need the same three fixes, though only
`nipperkin` has been tested.

## TL;DR

Out of the box you get **no sound card at all** — just HDMI. Three independent
problems stack up:

| # | Problem | Fix |
|---|---|---|
| 1 | SOF DSP firmware `sof-rn.ri` is not shipped by any distro | Extract it from a ChromeOS recovery image |
| 2 | No ALSA UCM profile for the `sof-rt5682s-max` card → PipeWire shows "Dummy Output" | Install the UCM profile in `ucm/` |
| 3 | **Upstream kernel bug**: speaker amp never enabled → speakers silent while headphones work | Patch `max98357a` (`patches/`, packaged as DKMS) |

Run them in order:

```sh
sudo ./scripts/01-install-firmware.sh   # downloads ~2 GB ChromeOS recovery image
sudo ./scripts/02-install-ucm.sh
sudo ./scripts/03-install-amp-fix.sh
sudo reboot
```

Then verify with `./scripts/diagnose.sh`.

---

## Problem 1 — missing SOF DSP firmware

### Symptom

No sound card is created. `aplay -l` lists only HDMI devices, `arecord -l` is
empty, and the kernel log says:

```
snd_sof_amd_renoir 0000:04:00.5: SOF firmware and/or topology file not found.
snd_sof_amd_renoir 0000:04:00.5:  Firmware file: amd/sof/community/sof-rn.ri
snd_sof_amd_renoir 0000:04:00.5:  Topology file: amd/sof-tplg/sof-rn-rt5682-max98360.tplg
snd_sof_amd_renoir 0000:04:00.5: error: sof_probe_work failed err: -2
```

### Why it happens

`amd/sof/community/sof-rn.ri` is the DSP firmware blob for the ACP audio
coprocessor. **No distribution ships it**, and the error message's own advice is
a dead end:

* `linux-firmware` (checked against upstream `WHENCE` at kernel.org and the
  GitLab mirror) contains **no** `amd/sof` directory at all — only MediaTek and
  Qualcomm SOF blobs.
* `firmware-sof-signed` (Debian/Ubuntu) is Intel-only — zero AMD files.
* [`thesofproject/sof-bin`](https://github.com/thesofproject/sof-bin), which the
  kernel message points you at, ships **Intel DSP binaries only**. It does
  contain the AMD *topology* files (`sof-rn-rt5682-max98360.tplg`), which is a
  trap: you can install the topology and still be missing the firmware.

The kernel asks for the `community/` subdirectory because SOF uses the
community key path on non-Intel-signed (Chromebook) hardware.

The only public source is a **ChromeOS recovery image**, where Google ships it
at `/lib/firmware/amd/sof/community/sof-rn.ri`.

### Fix

`scripts/01-install-firmware.sh` downloads the current guybrush recovery image,
extracts the ROOT-A partition with `7z`, pulls the files out with `debugfs`
(no root-mount or loop device needed), and installs:

```
/lib/firmware/amd/sof/community/sof-rn.ri     169152 bytes
/lib/firmware/amd/sof/community/sof-rn.ldc     79536 bytes   (debug log catalog, optional)
/lib/firmware/amd/sof-tplg/sof-acp.tplg         9343 bytes
/lib/firmware/amd/sof-tplg/sof-rn-rt5682-max98360.tplg -> sof-acp.tplg
/lib/firmware/amd/sof-tplg/sof-rn-rt5682-rt1019.tplg   -> sof-acp.tplg
```

The symlinks mirror how ChromeOS itself arranges these files.

**The firmware is not included in this repo** — it is Google/AMD proprietary and
not redistributable. The script fetches it from Google's own servers onto your
own device.

Reference checksum of the extracted blob (ChromeOS 16700.46.0, guybrush):

```
85b35d75fbe597e89870689d214472868e1b7c774d550488994a1302196ad511  sof-rn.ri
```

> **Topology note.** ChromeOS's `sof-acp.tplg` and sof-bin's
> `sof-rn-rt5682-max98360.tplg` are both 9343 bytes but are **not** identical.
> This repo uses ChromeOS's, on the principle that it is the pair Google ships
> and validates with that exact firmware build. The sof-bin one also produces a
> working card in testing.

### Result

```
snd_sof_amd_renoir 0000:04:00.5: Firmware info: version 2:0:0-5e3c1
snd_sof_amd_renoir 0000:04:00.5: Firmware: ABI 3:22:1 Kernel ABI 3:23:1
card 1: sofrt5682smax [sof-rt5682s-max], device 0: I2SSP (*) []
card 1: sofrt5682smax [sof-rt5682s-max], device 1: DMIC (*) []
```

---

## Problem 2 — no ALSA UCM profile

### Symptom

The card exists and raw ALSA playback to `hw:1,0` works, but PipeWire /
WirePlumber still shows only **Dummy Output** and no sources.

### Why it happens

`alsa-ucm-conf` has no profile for a card named `sof-rt5682s-max`, so
WirePlumber can't build a usable device profile. The community
[`chromebook-ucm-conf`](https://github.com/WeirdTreeThing/chromebook-ucm-conf)
repo only covers the RT1019 sibling (`sof-rt5682s-rt1`), because Cezanne
Chromebooks were sold mostly to enterprise and nobody had brought one to the
project — see [chromebook-linux-audio#165](https://github.com/WeirdTreeThing/chromebook-linux-audio/issues/165).

UCM profile directories are named after the **card name truncated to 15
characters**. `sof-rt5682s-max` is exactly 15 characters.

### Fix

`ucm/sof-rt5682s-max/` composes the profile entirely from stock `alsa-ucm-conf`
codec snippets, so it stays consistent with upstream:

* `/codecs/rt5682s/init.conf` — codec init (mixer/mux setup)
* `/codecs/rt5682s/headset.conf` — Headphones + Headset Mic, with jack detection
  on the `Headphone Jack` / `Headset Mic Jack` controls
* `/codecs/max98357a/speaker.conf` — Speaker, gated by `Spk Switch`
  (MAX98360A is driver-compatible with MAX98357A)

All PCMs are on I2S SP device 0; the internal DMIC is device 1, declared
directly in `HiFi.conf`.

Validate a UCM profile without installing it:

```sh
ALSA_CONFIG_UCM2=$PWD/ucm alsaucm -c sof-rt5682s-max set _verb HiFi list _devices
```

### Result

```
Sinks:   ACP/ACP3X/ACP6x Audio Coprocessor Headphones + Speaker
Sources: ACP/ACP3X/ACP6x Audio Coprocessor Headset Microphone
         ACP/ACP3X/ACP6x Audio Coprocessor Internal Microphone
Active Port: [Out] Speaker
```

---

## Problem 3 — speakers silent (upstream kernel bug)

### Symptom

Everything looks correct — card present, UCM loaded, `Spk Switch on`, PipeWire
unmuted with `Active Port: [Out] Speaker`, DSP DMA running (`hw_ptr` advancing
in `/proc/asound/card1/pcm0p/sub0/status`) — but the **built-in speakers are
completely silent**. Headphones, headset mic, internal mic and HDMI all work.

### Root cause

The MAX98360A is enabled by an `SD_MODE` GPIO. coreboot declares it for this
board in `src/mainboard/google/guybrush/variants/nipperkin/overridetree.cb`:

```
chip drivers/generic/max98357a
        register "hid" = ""MX98360A""
        register "sdmode_gpio" = "ACPI_GPIO_OUTPUT_ACTIVE_HIGH(GPIO_70)"
        register "sdmode_delay" = "5"
```

That pin never goes high. It reads `output ↓` (`0x840000`) at idle **and**
during playback, so the amp stays in shutdown.

The driver does own the pin — exporting it via `/sys/class/gpio` fails with
`EBUSY`, so ACPI and the `_DSD` mapping are fine. It simply never asserts it,
and the reason is in `sound/soc/amd/acp/acp-mach-common.c`:

```c
if (drv_data->hs_cpu_id == I2S_SP) {
        links[i].name = "acp-headset-codec";
        links[i].cpus = sof_sp;            /* "acp-sof-sp" */
        ...
}

if (drv_data->amp_cpu_id == I2S_SP) {
        links[i].name = "acp-amp-codec";
        if (drv_data->acp_rev == ACP_RN_PCI_ID) {
                links[i].cpus = sof_sp;    /* SAME DAI as the headset link */
        } else {
                links[i].cpus = sof_sp_virtual;   /* every other ACP rev */
        }
        ...
}
```

On Renoir *only*, both backend links are built on the same `acp-sof-sp` CPU DAI.
Every other ACP revision gives the amp its own `sof_sp_virtual` DAI. With two
backends sharing one DAI, only the first goes active — visible in debugfs:

```
/sys/kernel/debug/asoc/sof-rt5682s-max/0000:04:00.5/dapm/ACPSP0.OUT
    ACPSP0.OUT: On    stream acp-headset-codec active
    out "static" "HiFi Playback"  "MX98360A:00"      <- amp is wired up
    out "static" "AIF1 Playback"  "i2c-RTL5682:00"   <- headset codec

/sys/kernel/debug/asoc/sof-rt5682s-max/MX98360A:00/dapm/HiFi Playback
    HiFi Playback: On    stream HiFi Playback inactive   <- never triggered
```

The DAPM graph is complete and powered, but the amp's backend PCM never starts,
so `max98357a_daiops_trigger()` — the only place the driver asserts `SD_MODE` —
is never called:

```c
static int max98357a_daiops_trigger(...)
{
        if (!max98357a->sdmode)
                return 0;
        switch (cmd) {
        case SNDRV_PCM_TRIGGER_START:
                ...
                gpiod_set_value(max98357a->sdmode, 1);
```

This affects any Renoir board where a MAX98360A shares the SP port with a
headset codec — in practice, guybrush Chromebooks. **Mainline is still affected**
(checked against `torvalds/linux` master): the Renoir special-case and the
codec's trigger-only assertion are both unchanged, so no kernel upgrade fixes
this.

### Fix

`patches/0001-ASoC-max98357a-assert-SD_MODE-from-DAPM-power-event.patch` makes
the codec drive `SD_MODE` from its DAPM power event, which *does* fire, while
leaving the existing trigger path untouched:

```c
if (event & SND_SOC_DAPM_POST_PMU) {
        max98357a->sdmode_switch = 1;
        if (max98357a->sdmode) {
                mdelay(max98357a->sdmode_delay);
                gpiod_set_value(max98357a->sdmode, 1);
        }
} else if (event & SND_SOC_DAPM_POST_PMD) {
        max98357a->sdmode_switch = 0;
        if (max98357a->sdmode)
                gpiod_set_value(max98357a->sdmode, 0);
}
```

`scripts/03-install-amp-fix.sh` builds it as a DKMS module
(`snd-soc-max98357a-guybrush`) so it is rebuilt automatically on kernel updates.
It installs to `updates/`, which takes precedence over the in-tree module.

This is a **workaround, not the upstream fix.** Properly, the amp backend should
get its own DAI on Renoir like every other ACP revision — but with the shipped
topology, `acp-sof-sp-virtual` has no DAPM widget or pipeline, so a backend on
it would still never be reachable. Fixing it that way needs a topology change
too. The codec-side workaround is small, contained and reversible.

Known trade-off: the amp is now enabled whenever the DAPM path is powered rather
than exactly per-stream, so it may idle enabled while the `Spk Switch` is on.

### Uninstall

```sh
sudo dkms remove -m snd-soc-max98357a-guybrush -v 1.0 --all
sudo rm -f /lib/modules/$(uname -r)/updates/snd-soc-max98357a.ko
sudo depmod -a && sudo reboot
```

---

## Verifying

`./scripts/diagnose.sh` prints the state of all three fixes. On a working
system:

```
firmware : /lib/firmware/amd/sof/community/sof-rn.ri present
card     : card 1: sofrt5682smax [sof-rt5682s-max]
ucm      : /usr/share/alsa/ucm2/conf.d/sof-rt5682s-max present
module   : /lib/modules/<ver>/updates/snd-soc-max98357a.ko (loaded, patched)
sink     : ...Headphones + Speaker   Active Port: [Out] Speaker
gpio 70  : output ↑ during playback     <- the amp is actually enabled
```

The GPIO line is the definitive check for problem 3 — it must read `output ↑`
(`0xc40000`) while audio plays. Requires root to read
`/sys/kernel/debug/gpio`.

## What works

| | |
|---|---|
| Built-in speakers | works (with the DKMS patch) |
| Headphones + jack detection | works |
| Headset microphone | works |
| Internal DMIC | works |
| HDMI/DP audio | works (was never broken — separate card) |
| Bluetooth audio | works |

## Credits

* [WeirdTreeThing/chromebook-linux-audio](https://github.com/WeirdTreeThing/chromebook-linux-audio)
  — the reference project for Chromebook audio on Linux; its structure and UCM
  conventions informed this work. It covers Stoney, Picasso, Mendocino and the
  Intel platforms, but not Cezanne.
* [MrChromebox](https://mrchromebox.tech/) — the UEFI firmware that makes any of
  this possible.
* Sound Open Firmware, coreboot and the ALSA/ASoC developers.

## Licence

Documentation and scripts: MIT (see `LICENSE`).

`dkms/max98357a.c` is derived from `sound/soc/codecs/max98357a.c` in Linux
v6.14 and remains **GPL-2.0**, with its original copyright and SPDX header
intact.

No firmware blobs are included or redistributed.
