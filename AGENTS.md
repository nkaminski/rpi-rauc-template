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
   - `overlay/boot/firmware/<app>.yaml` (optional runtime config template editable on the FAT32 partition; leave networking in the template's standard Netplan v2 `network.yaml` and SSH keys in `authorized_keys`)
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
1. **BCM2835 Hardware Watchdog Limit:** `overlay/etc/systemd/system.conf.d/watchdog.conf` MUST keep `RuntimeWatchdogSec <= 15s` on multi-core Pis (`14s` default) and `off` by default on single-core Pi 1 (`KERNEL_IMG=kernel.img`, where early boot can exceed 15 s); override via `RUNTIME_WATCHDOG_SEC` in `appliance.env`.
2. **Read-Only FAT32 Boot Partition:** `/boot/firmware` (`/dev/mmcblk0p1`) is mounted `ro` in `/etc/fstab` (only briefly remounted `rw` once on first boot to persist `/boot/firmware/ssh-host-keys/`). The redundant dual-CRC U-Boot environment lives in the unpartitioned 8 MiB gap before `p1` (`0x400000` and `0x420000`, `0x20000` bytes each) — keep `image-builder/uboot/rpi_rauc.fragment`, `overlay/etc/fw_env.config`, and `GAP_SIZE_MB=8` in `image-builder/build.sh` strictly synchronized.
3. **Self-Contained A/B Slots & Safe U-Boot Handoff:** Each ext4 rootfs slot (`p2` Slot A, `p3` Slot B, `SLOT_SIZE_MB=2560` MiB) carries its own kernel (`/boot/zImage` for `armhf`, uncompressed `/boot/Image` for `arm64`) and `/boot/uInitrd` (single-kernel OverlayFS initramfs). `boot.cmd` MUST unset `fdt_high` and `initrd_high` before `bootz`/`booti` (so Pi 1 `zImage` decompression never overwrites `${fdt_addr}` at `0x100`), skip empty slots without `/boot/Image` or `/boot/zImage`, and `reset` on boot failure. `rpi_rauc.fragment` disables PXE/DHCP fallback. `build.sh` compiles `boot.cmd` into `boot.scr` on every build.
4. **Standard Boot Config, `networkd`, & Per-Device SSH Keys:** Keep `scripts/appliance-boot-config.sh` a minimal POSIX `/bin/sh` script applying optional `/boot/firmware/hostname`, Netplan v2 `/boot/firmware/network.yaml` (`renderer: networkd`, with `network-config` fallback, via `/usr/lib/netplan/generate`), `/boot/firmware/authorized_keys`, and one-time per-device Ed25519/ECDSA host keys in `/boot/firmware/ssh-host-keys/`. Keep `rauc-service` and `systemd-resolved` installed (with `/etc/resolv.conf` symlinked to `/run/systemd/resolve/stub-resolv.conf` in `build.sh`).
5. **Immutable OS Hygiene:** Purge `cloud-init`, `rpi-cloud-init-mods`, `userconf-pi`, `network-manager`, `bluez`, `man-db`, `apparmor`, `alsa-utils`, `dphys-swapfile`, `modemmanager`, `triggerhappy` (plus `rpi-eeprom` on `armhf` only). Keep `cron`, `logrotate`, `keyboard-configuration`, `console-setup`, `wpasupplicant`, `udisks2`, and `rsync` installed; run `ldconfig` in the chroot and mask `ldconfig.service` + unused boot services.
6. **Base vs. App `config.txt`:** Keep `overlay/boot/firmware/config.txt` minimal (`kernel=u-boot.bin`, `dtparam=watchdog=on`, `include config.app.txt`) so downstream appliances can enable or disable audio/video/overlays via `overlay/boot/firmware/config.app.txt`. Avoid negative `over_voltage` in `config.app.txt` for reliability.
7. **Bounded RAM Logs:** Keep `Storage=volatile` and `RuntimeMaxUse=16M` in `overlay/etc/systemd/journald.conf.d/volatile.conf` so 256 MB / 512 MB Pi 1/Zero boards never OOM under OverlayFS.
8. **Container Rebuild Boundary:** Only `image-builder/Containerfile` and `image-builder/uboot/rpi_rauc.fragment` require a container rebuild (`REBUILD_BUILDER=1`). `boot.cmd` is compiled to `boot.scr` dynamically by `build.sh`.

## Verification Commands
Always run before finishing any change:
```bash
bash -n appliance.env app/install.sh scripts/generate-keys.sh image-builder/build.sh image-builder/customize-chroot.sh
sh -n scripts/appliance-boot-config.sh scripts/appliance-dev-mode.sh
```
