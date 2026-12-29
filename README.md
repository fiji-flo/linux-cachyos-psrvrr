# intel-psr-vrr

Why Intel's Linux display driver (i915/xe) refuses panel self-refresh (PSR)
while variable refresh (VRR) is active, and an experiment to lift that.

**Status:** works — the patched kernel runs on a Framework Laptop 13 Pro with
PSR2 and VRR active together. The patch is current for 7.4 (CachyOS
7.4.0-6). 

## Results

| Date | Kernel | Panel | Result |
| --- | --- | --- | --- |
| 2026-12-23 | 7.3.9-1-cachyos + patch | CSOT MND508ZB1-1 | PSR2 stays enabled with VRR on in the compositor; no flicker, no kernel errors; reported sound after further checks |

## Findings

Sources are the kernel tree at v7.4, mainline and drm-tip (December 2026),
and the commit history of `drivers/gpu/drm/i915/display/intel_psr.c`.

### The block is driver policy, not a hardware limit

`_psr_compute_config()` contains:

```c
/*
 * Currently PSR doesn't work reliably with VRR enabled.
 */
if (crtc_state->vrr.enable)
        return false;
```

It dates from commit `38ff8d2824b7` (January 2021), whose message is:

> Even though our HW supports PSR + VRR, the available panels do not work
> reliably with PSR and VRR together. So if user requested VRR and is
> supported by HW enable that and do not enable PSR in that case.

The only hardware limit in the history is an early Alder Lake-P stepping
(`Wa_16011303918`), which has its own separate check.

### It applies to PSR1/PSR2 only

| Date | Commit | Effect |
| --- | --- | --- |
| 2021-01 | `38ff8d2824b7` | PSR refused when VRR is enabled |
| 2024-11 | `f2afd9035ebd` | Panel Replay refused too (idle timeouts, FIFO underruns) |
| 2025-05 | `9856a688e4bc` | Panel Replay allowed again: "All VRR modes are supposed to work with Panel Replay" |
| 2026-02 | `129a4da11707` | PSR frame-change event driven by `TRANS_PUSH` on Lunar Lake and later |

So in v7.4, VESA Panel Replay may run with VRR and PSR may not. The check is
unchanged in drm-tip, and upstream work on combining self-refresh with VRR
targets Panel Replay (Adaptive-Sync SDP handling), not PSR.

### What "VRR enabled" means on Panther Lake

From display version 30 the VRR timing generator is always in use
(`intel_vrr_always_use_vrr_tg()`), so PSR2 already runs on it in fixed-rate
mode. `vrr.enable` is only set once the compositor turns on the `VRR_ENABLED`
property; that is the moment PSR is dropped.

Link-off-between-frames (LOBF) is no substitute: it requires a fixed refresh
rate and no PSR. With VRR active the link therefore gets no power saving.

### AMD hit the same wall

amdgpu commits `d7879340e987` (2025-01) and `69a46ce1f15b` (2025-04) disabled
both PSR and Replay while VRR is active: "Replay and PSR will cause some
video corruption while VRR is enabled". That code has since been restructured
and it is unconfirmed whether the gate still exists in v7.4.

### Software or firmware?

- **Source side:** kernel driver only. No Intel firmware or BIOS setting is
  involved in the refusal.
- **Sink side:** whether the picture stays correct depends on the panel's
  timing controller, whose firmware cannot be changed from the laptop.

For the CSOT MND508ZB1-1 the driver already sends an Adaptive-Sync SDP when
VRR is possible (eDP panels that support the SDP always get version 2), so
the panel is told the frame timing. Whether it uses that during PSR2 is the
open question, and only a test answers it.

## Experiment

`0001-drm-i915-psr-allow-PSR-with-VRR-enabled.patch` removes the check. It
is made against v7.4 (CachyOS 7.4.0-6). It lifts the restriction for every
panel, so it is a test patch, not something to upstream as is.

### Building a test kernel (CachyOS)

```sh
./build-kernel.sh            # the kernel version you are running
./build-kernel.sh latest     # or whatever CachyOS ships now
./build-kernel.sh 7.4.0-6    # or an explicit version
```

The script clones CachyOS's `linux-cachyos` packaging, picks the PKGBUILD for
that version, adds the patch and renames the package to
`linux-cachyos-psrvrr`. It then runs `makepkg` and prints the `pacman -U`
command; it installs nothing itself. The renamed package installs next to the
stock kernel, so the stock one stays available in the boot menu.

The kernel source comes from git, not from the release tarball, and the build
tree is kept between runs:

- `build/linux.git` is a shallow clone of `CachyOS/linux` holding only the
  tag being built. The first run downloads about 300 MB. Later versions fetch
  only the objects that changed, usually a few MB or less.
- The tree is checked out at `build/linux-cachyos/linux-cachyos/src/linux`
  and updated in place, so `make` recompiles only what changed. Expect it to
  grow to tens of GB with build output.
- The source tag comes from the PKGBUILD, and a package release does not
  always have a new one: 7.4.0-6 builds tag `cachyos-7.4.0-5`.
- The tag's PGP signature is checked against the keys listed in the PKGBUILD.
  Import them once with the `gpg --recv-keys` command the script prints, or
  pass `-- --skippgpcheck`.

Options:

- `--prepare-only` stops after writing the PKGBUILD, to inspect it first.
- Arguments after `--` go to `makepkg`. `-- --cleanbuild` throws the tree
  away and builds from scratch; use it if an incremental build misbehaves.
- Everything goes in `build/` here (git-ignored); set `WORKDIR` to move it.
- CachyOS's PKGBUILD options are environment variables, so for example
  `_localmodcfg=yes ./build-kernel.sh` builds only the modules in your
  modprobed-db database, which is much faster. Changing these between runs
  changes the config and recompiles most of the tree.

Coming from the tarball version of this script: delete the old
`build/linux-cachyos/linux-cachyos/src/cachyos-*` directory. The script stops
and says so if it finds one.

Remove the kernel again with `sudo pacman -R linux-cachyos-psrvrr
linux-cachyos-psrvrr-headers`.

### Keeping it up to date

After a `pacman -Syu` that updated `linux-cachyos`:

```sh
./update-kernel.sh
```

It compares the installed `linux-cachyos` and `linux-cachyos-psrvrr`
versions. If they differ it asks, builds the patched kernel for the new
version and installs it with `sudo pacman -U`. If they match it says so and
exits. `-y` skips the question; arguments after `--` go to `makepkg`.

- The build is incremental (see above), and old packages in the build
  directory are removed after a successful build.
- Keep the stock `linux-cachyos` package installed. Its version is what this
  follows, and it is the fallback kernel.
- The install step asks for your sudo password at the end of the build. If
  that times out, run the script again: it installs without rebuilding.
- Optional reminder: `sudo ./update-kernel.sh --hook` makes pacman print a
  line naming this script whenever `linux-cachyos` is installed or upgraded
  (`--unhook` removes it). The hook only prints; it runs nothing.

### Testing

With the patched kernel booted and VRR switched on in the compositor:

```sh
sudo sh -c 'cat /sys/kernel/debug/dri/*/i915_edp_psr_status'   # expect "PSR2 enabled"
sudo dmesg | grep -iE 'psr|underrun|fault'
```

Things to watch for: flicker or brightness pumping when the refresh rate
changes, stale or torn regions, "Timed out waiting PSR idle state" or FIFO
underrun messages. `../panel-replay-probe/watch.py` logs the PSR state and
the panel's status register (`0x2008`) over time.

To compare with PSR off on the same kernel, without rebooting:

```sh
# 1 = PSR off, 3 = force PSR1, 0 = back to default
sudo sh -c 'for f in /sys/kernel/debug/dri/*/i915_edp_psr_debug; do echo 1 > $f; done'
```
