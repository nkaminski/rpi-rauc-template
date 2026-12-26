# rpi-rauc-template

Reusable builder for **immutable Raspberry Pi OS (`armhf` and `arm64`) appliances** with **RAUC + mainline U-Boot atomic A/B OTA updates**, OverlayFS, and read-only FAT32 `/boot/firmware`.

## Key Features
- **Atomic A/B OTA:** Signed RAUC `verity` bundles (`p2` Slot A / `p3` Slot B, `adaptive=block-hash-index`), mainline U-Boot with redundant dual-CRC raw MMC env (`0x400000` / `0x420000`), empty-slot skipping, no PXE/DHCP fallback, optional auto-provisioned `/data` partition (`p4`) in remaining SD space, and automatic commit via `appliance-rauc-good.service` (switching the ACT LED from off → `heartbeat`).
- **Immutable & Fast-Booting OS:** OverlayFS (`overlayroot=tmpfs`), read-only `/boot/firmware`, volatile `16M` journald cap, `systemd-networkd` + `systemd-resolved` (via `/usr/lib/netplan/generate` C binary), `en_US.UTF-8` + US keymap, `tty1` autologin for `admin`, and stripped first-boot/desktop bloat (`cloud-init`, `userconf-pi`, `network-manager`, `man-db`, `bluez`, `apparmor`, etc. purged; `raspi-config`, `cron` + `logrotate`, `wpasupplicant`, `udisks2`, `rsync`, and `rpi-eeprom` on `arm64` kept).
- **Multi-Pi (`armhf` & `arm64`):** Presets for Pi 1/Zero (`armhf`) through Pi 3/4/5/Zero 2 W (`arm64`) in [appliance.env](appliance.env). Hardware watchdog defaults to `14s` on multi-core Pis and `off` on single-core Pi 1 (`KERNEL_IMG=kernel.img`).

## Boot Architecture

![Raspberry Pi Immutable A/B Boot Flow](docs/boot-flowchart.png)

## Boot Partition Configuration (FAT32 `/boot/firmware`)

Mounted **read-only (`ro`)** at runtime and preserved across RAUC updates:

| File | Purpose |
| :--- | :--- |
| `network.yaml` | Standard Netplan v2 (`renderer: networkd`, `dhcp-identifier: mac`, optional `wifis:`; `network-config` also accepted). |
| `hostname` | Optional single-line hostname override, applied before `systemd-networkd` and mDNS start. |
| `authorized_keys` | OpenSSH public keys for key-only `admin` login (password and root SSH logins disabled). |
| `ssh-host-keys/` | Auto-generated once on first boot (Ed25519 + ECDSA); unique per Pi and preserved across OTA updates. |
| `config.txt` | Base firmware config (`u-boot.bin`, `dtparam=watchdog=on`, `dtparam=act_led_trigger=none`, `include config.app.txt`). |
| `config.app.txt` | App-specific firmware overrides (framebuffers, `gpu_mem`, audio, overlays). |

## Quick Start

1. **Create a sibling appliance repo** with `appliance.env` (`APP_NAME`, `BUNDLE_VERSION`, `RAUC_COMPATIBLE`, `HOSTNAME`, `HEALTHCHECK_UNIT`), `app/install.sh`, `src/`, and optional `overlay/`.
2. **Generate signing keys (once):**
   ```bash
   ./scripts/generate-keys.sh ./keys
   ```
3. **Build the container builder** (only when `Containerfile` or `uboot/rpi_rauc.fragment` changes; `boot.cmd` compiles dynamically):
   ```bash
   source appliance.env
   docker build -f image-builder/Containerfile \
     --build-arg ARCH="$ARCH" --build-arg UBOOT_DEFCONFIG="$UBOOT_DEFCONFIG" \
     -t "rpi-rauc-builder-${ARCH}-${UBOOT_DEFCONFIG}" image-builder/
   ```
4. **Build image & signed RAUC bundle** (pass `-e BUNDLE_ONLY=1` for fast OTA-only builds; `XZ_LEVEL=3` default):
   ```bash
   docker run --rm --privileged \
     -v "$PWD/../rpi-rauc-template:/template:ro" -v "$PWD:/work" -v "$PWD/keys:/keys:ro" \
     "rpi-rauc-builder-${ARCH}-${UBOOT_DEFCONFIG}"
   ```
5. **Remote atomic OTA update** (serve `dist/` with an HTTP Range-capable server such as `caddy`; Python's `http.server` lacks `Range` support):
   ```bash
   # Build host:
   caddy file-server --root dist --listen :8000

   # Target Pi:
   ssh admin@<pi-host> "sudo rauc install http://<host-ip>:8000/<APP_NAME>-<VER>.raucb && sudo reboot"
   ssh admin@<pi-host> "sudo rauc status"
   ```
6. **Developer Mode** (temporary mutable `/` and `rw` `/boot/firmware`, automatically re-enabling HDMI console in `config.app.txt`):
   ```bash
   ssh admin@<pi-host> "sudo appliance-dev-mode enable"   # enable | disable | status
   ```

## License
MIT — see [LICENSE](LICENSE).
