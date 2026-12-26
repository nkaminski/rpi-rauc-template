# AGENTS.md — rpi-rauc-template

## Project Purpose
Reusable template and shared build pipeline for **immutable Raspberry Pi OS (`armhf` and `arm64`) appliances** using **RAUC + mainline U-Boot** for atomic A/B remote OTA updates with automatic hardware-watchdog rollback.

Keep this repository **100% generic** — never add application-specific packages, services, or secrets here.

---

## Guide for Agents: Creating a New Appliance Image From This Template

When asked to build a new purpose-specific Raspberry Pi appliance using this template, create a **sibling repository** (e.g., `../<app-name>`) rather than duplicating `Containerfile`, U-Boot configs, RAUC `system.conf`, `fw_env.config`, or generic systemd hardening files:

1. **Create `appliance.env`** overriding only what differs from `rpi-rauc-template/appliance.env`:
   - `APP_NAME` (filename prefix for `dist/<APP_NAME>-ab.img.xz` and `.raucb`)
   - `RAUC_COMPATIBLE` (unique compatibility ID per appliance/hardware model)
   - `HOSTNAME`, `ADMIN_USER` (defaults to `admin`)
   - `HEALTHCHECK_UNIT` (the main app's systemd unit, ideally `Type=notify` with `READY=1`, which must succeed before `appliance-rauc-good.service` calls `rauc status mark-good`)
   - Hardware preset if not Pi 1/Zero: `ARCH` (`armhf` or `arm64`), `UBOOT_DEFCONFIG`, `KERNEL_IMG`, `INITRD_IMG`, `DTB_GLOB`, `BASE_IMAGE_URL`
2. **Add application code** in `src/` (automatically staged to `/tmp/src` inside the chroot) and/or `app/` (staged to `/tmp/app`).
3. **Add `app/install.sh`** (executable chroot hook) to:
   - Install app-only Debian APT packages (`apt-get install -y --no-install-recommends ...`)
   - Create an unprivileged service user if needed
   - Copy app files from `/tmp/src` or `/tmp/app` into place
   - Enable the app's systemd service(s) (`systemctl enable <service>`)
4. **Add app-specific `overlay/` files** (layered over `rpi-rauc-template/overlay/`):
   - `overlay/etc/systemd/system/<app>.service` (recommend `Type=notify`, `WatchdogSec=15s`, `Restart=always`, `StartLimitAction=reboot-force`, `ProtectSystem=strict`)
   - `overlay/boot/firmware/config.app.txt` (optional Pi firmware overrides included by base `config.txt`, e.g., disabling HDMI/audio or enabling overlays)
   - `overlay/boot/firmware/<app>.yaml` (optional runtime config template editable on the FAT32 partition; leave networking in the template's upstream Raspberry Pi OS Netplan v2 `network-config` and SSH keys in `authorized_keys`)
5. **Add a thin `scripts/build-image.sh` wrapper** that:
   - Sources `$TEMPLATE_DIR/appliance.env` then `$REPO_ROOT/appliance.env`
   - Builds the container image from `$TEMPLATE_DIR/image-builder/Containerfile` if missing (or `REBUILD_BUILDER=1`)
   - Runs the container (`--rm --privileged`) mounting `$TEMPLATE_DIR:/template:ro`, `$REPO_ROOT:/work`, and `$KEY_DIR:/keys:ro` with `-e BUNDLE_VERSION=...`
6. **Generate keys and build:**
   ```bash
   ../rpi-rauc-template/scripts/generate-keys.sh ~/.<app>-keys
   BUNDLE_VERSION=1.0.0 ./scripts/build-image.sh
   ```
7. **Verify outputs:**
   - Check `shasum -a 256 -c dist/*.sha256`
   - Verify the bundle signature with `rauc info --keyring=... dist/<APP_NAME>-<VER>.raucb`

---

## Critical Invariants (Do Not Break)
1. **BCM2835 Hardware Watchdog Limit:** `overlay/etc/systemd/system.conf.d/watchdog.conf` MUST keep `RuntimeWatchdogSec <= 15s` (`14s` default); values > 15 s overflow the BCM2835 hardware timer and cause boot loops.
2. **Read-Only FAT32 Boot Partition:** `/boot/firmware` (`/dev/mmcblk0p1`) is mounted `ro` in `/etc/fstab`. The redundant dual-CRC U-Boot environment lives in the unpartitioned 8 MiB gap before `p1` (`0x400000` and `0x420000`, `0x20000` bytes each) — keep `image-builder/uboot/rpi_rauc.fragment`, `overlay/etc/fw_env.config`, and `GAP_SIZE_MB=8` in `image-builder/build.sh` strictly synchronized.
3. **Self-Contained A/B Slots:** Each ext4 rootfs slot (`p2` Slot A, `p3` Slot B, `SLOT_SIZE_MB=2560` MiB) carries its own kernel (`/boot/zImage` for `armhf`, uncompressed `/boot/Image` for `arm64`) and `/boot/uInitrd` (with OverlayFS initramfs). U-Boot passes `${fdt_addr}` prepared by `start.elf` so `config.txt` `dtparam=`/`dtoverlay=` settings are preserved; `overlays/` is copied to `p1` automatically, and `arm_64bit=1` is injected into `p1/config.txt` when `ARCH=arm64`.
4. **Standard Boot Config Only:** Keep `scripts/appliance-boot-config.sh` a minimal POSIX `/bin/sh` script applying optional `/boot/firmware/hostname` and copying standard Netplan v2 `/boot/firmware/network-config` (with `network.yaml` fallback) and `/boot/firmware/authorized_keys` to `/run` (no custom network syntax, no Python dependency in the base template).
5. **Base vs. App `config.txt`:** Keep `overlay/boot/firmware/config.txt` minimal (`kernel=u-boot.bin`, `dtparam=watchdog=on`, `include config.app.txt`) so downstream appliances can enable or disable audio/video/overlays via `overlay/boot/firmware/config.app.txt`. Avoid negative `over_voltage` in `config.app.txt` for reliability.
6. **Bounded RAM Logs:** Keep `Storage=volatile` and `RuntimeMaxUse=16M` in `overlay/etc/systemd/journald.conf.d/volatile.conf` so 256 MB / 512 MB Pi 1/Zero boards never OOM under OverlayFS.
7. **Container Rebuild Boundary:** Only `image-builder/Containerfile`, `image-builder/uboot/rpi_rauc.fragment`, and `image-builder/uboot/boot.cmd` are baked into the container image. Everything else is mounted at runtime.

## Verification Commands
Always run before finishing any change:
```bash
bash -n appliance.env app/install.sh scripts/generate-keys.sh image-builder/build.sh image-builder/customize-chroot.sh
sh -n scripts/appliance-boot-config.sh scripts/appliance-dev-mode.sh
```
