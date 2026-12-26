# rpi-rauc-template

Reusable template for building **immutable Raspberry Pi OS (`armhf` and `arm64`) appliances** with **RAUC + mainline U-Boot atomic A/B remote updates** and automatic hardware-watchdog rollback.

## Features
- **Atomic A/B OTA & Rollback:** Signed RAUC `verity` bundles (`p2` Slot A / `p3` Slot B), mainline U-Boot with redundant dual-CRC raw MMC env (`0x400000` / `0x420000`), and automatic commit via `appliance-rauc-good.service` once `HEALTHCHECK_UNIT` is ready.
- **Immutable OS:** Native Raspberry Pi OS OverlayFS (`overlayroot=tmpfs`), read-only `/boot/firmware` (`ro`), and a `16M` volatile RAM journald cap.
- **FAT32 Runtime Config:** Optional `hostname` override, upstream Raspberry Pi OS Netplan v2 (`network-config`), and key-only SSH (`authorized_keys`) applied at early boot and preserved across OTA updates.
- **Hardware Watchdog & Clean Base Config:** Broadcom 14 s hardware watchdog (`dtparam=watchdog=on`) and `kernel=u-boot.bin` in base `config.txt`; apps customize audio/video/power via `include config.app.txt`.
- **Multi-Pi Ready (`armhf` & `arm64`):** Defaults to Pi 1 / Zero (`armhf`, `rpi_defconfig`); presets for Pi 2, Pi 3, Pi 4, Pi 5, and Zero 2 W (`arm64`, `rpi_arm64_defconfig`) in [appliance.env](appliance.env). Device tree `overlays/` are copied automatically.

---

## Boot Architecture

![Raspberry Pi Immutable A/B Boot Flow](docs/boot-flowchart.png)

```mermaid
flowchart LR
    A["1. Pi Firmware (p1 FAT32, RO)<br/>config.txt -> u-boot.bin"] --> B["2. U-Boot A/B<br/>Redundant MMC env (0x400000)<br/>Pick Slot A (p2) or Slot B (p3)"]
    B --> C["3. Linux + OverlayFS<br/>Active slot RO + RAM tmpfs<br/>/boot/firmware mounted RO"]
    C --> D["4. Boot Config -> /run<br/>hostname + network-config +<br/>authorized_keys (zero SD writes)"]
    D --> E["5. App READY & RAUC Commit<br/>HEALTHCHECK_UNIT ready<br/>rauc status mark-good"]
    E -. "Crash / 14s watchdog reset<br/>Auto-fallback to previous slot" .-> B
```

---

## Boot Partition Configuration (FAT32 `bootfs`)

Partition 1 (`bootfs`, FAT32) is mounted **read-only (`ro`)** at runtime and **never overwritten by RAUC updates**. Insert the SD card into any PC to edit:

| File | Purpose | Notes |
| :--- | :--- | :--- |
| `hostname` | Optional hostname override (single line, e.g. `kitchen-sensor`) | If present and non-empty, updates `/etc/hostname`, `127.0.1.1` in `/etc/hosts`, and kernel hostname in the tmpfs overlay before NetworkManager and mDNS start. |
| `network-config` | Upstream Raspberry Pi OS **Netplan v2** network config (DHCP default, or static IPv4) | Copied to `/run/netplan/99-appliance.yaml` (`0600`) and applied via `netplan generate` before networking starts (`network.yaml` is also accepted as a fallback). |
| `authorized_keys` | SSH public keys for key-only login (`ssh admin@<pi-ip>`) | Copied to `/run/appliance-ssh/authorized_keys` (`0644`); password and root SSH logins are disabled. |
| `config.txt` | Base Pi firmware config | Chain-loads `u-boot.bin`, enables `dtparam=watchdog=on`, and includes `config.app.txt`. |
| `config.app.txt` | App-specific firmware overrides | Optional per-appliance settings (HDMI/framebuffer, audio, `gpu_mem`, overlays, power tuning). |

---

## Quick Start

### 1. Create an Appliance Repo (Recommended: Shared Template)
Keep `rpi-rauc-template` in a sibling directory (`../rpi-rauc-template`) and put only app-specific files in your appliance repo:
- `appliance.env` — override `APP_NAME`, `RAUC_COMPATIBLE`, `HOSTNAME`, `HEALTHCHECK_UNIT`, and target Pi hardware.
- `app/install.sh` — chroot hook installing your Debian packages, app code (staged at `/tmp/src` or `/tmp/app`), and enabling your systemd unit(s).
- `overlay/` — optional app-specific `/etc/` or `/boot/firmware/` files layered over this template.

*(You can also fork/copy this repo directly and mount only `/work`.)*

### 2. Generate Signing Keys (One-Time)
```bash
./scripts/generate-keys.sh ~/.rpi-rauc-keys
```

### 3. Build the Container Builder (Only When `Containerfile` or `uboot/*` Changes)
```bash
source appliance.env
docker build -f image-builder/Containerfile \
  --build-arg ARCH="$ARCH" \
  --build-arg UBOOT_DEFCONFIG="$UBOOT_DEFCONFIG" \
  -t "rpi-rauc-builder-${ARCH}" image-builder/
```

### 4. Build the A/B Image & Signed RAUC Bundle
```bash
docker run --rm --privileged \
  -v "$PWD/../rpi-rauc-template:/template:ro" \
  -v "$PWD:/work" \
  -v "$HOME/.rpi-rauc-keys:/keys:ro" \
  -e BUNDLE_VERSION=1.0.0 \
  rpi-rauc-builder
```

Outputs in `dist/`:
- `dist/<APP_NAME>-ab.img.xz` — flashable A/B SD card image (requires **≥ 8 GB** SD card; set `XZ_LEVEL=6` for smaller/slower compression, default `3`)
- `dist/<APP_NAME>-1.0.0.raucb` — signed RAUC OTA bundle (set `BUNDLE_ONLY=1` to skip building the SD image for faster OTA-only builds)

### 5. Remote Atomic OTA Update
Rebuild with a bumped `BUNDLE_VERSION`, then stream over HTTP straight to the inactive SD slot (avoids buffering in RAM):

```bash
# Build host:
python3 -m http.server 8000 --directory dist

# Target Pi:
ssh admin@<pi-ip> "sudo rauc install http://<host-ip>:8000/<APP_NAME>-1.1.0.raucb && sudo reboot"
ssh admin@<pi-ip> "rauc status"
```

### 6. Developer Mode (Temporary Mutable Root & Boot)
To temporarily reboot into the active rootfs with OverlayFS disabled and `/boot/firmware` mounted read-write (for live debugging or config tweaks):

```bash
ssh admin@<pi-ip> "sudo appliance-dev-mode enable"   # Sets U-Boot DEV_MODE=1 and reboots rw
ssh admin@<pi-ip> "sudo appliance-dev-mode status"   # Check current & next-boot mode
ssh admin@<pi-ip> "sudo appliance-dev-mode disable"  # Returns to immutable OverlayFS + ro boot
```

## License
MIT — see [LICENSE](LICENSE).
