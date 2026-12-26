#!/usr/bin/env bash
# Generic Raspberry Pi + RAUC + U-Boot A/B image and OTA bundle builder.
# Supports both standalone mode (/work is the template) and downstream app mode
# (/template is rpi-rauc-template:ro and /work is the app repository).
#
# Emits:
#   1. Signed RAUC OTA bundle:   dist/<APP_NAME>-<BUNDLE_VERSION>.raucb
#   2. Flashable A/B SD image:   dist/<APP_NAME>-ab.img.xz
set -euo pipefail

TEMPLATE_DIR="${TEMPLATE_DIR:-/template}"
if [[ ! -d "$TEMPLATE_DIR" ]]; then
    TEMPLATE_DIR="/work"
fi

CLI_BUNDLE_VERSION="${BUNDLE_VERSION:-}"

# Load template defaults first, then override with app-specific appliance.env
# shellcheck source=/dev/null
source "$TEMPLATE_DIR/appliance.env"
if [[ "$TEMPLATE_DIR" != "/work" && -f /work/appliance.env ]]; then
    # shellcheck source=/dev/null
    source /work/appliance.env
fi

ARCH="${ARCH:-armhf}"
HOST_ARCH="$(uname -m)"
QEMU_BIN=""
case "$ARCH" in
    armhf) [[ "$HOST_ARCH" == arm* ]] || QEMU_BIN="qemu-arm-static" ;;
    arm64) [[ "$HOST_ARCH" == "aarch64" ]] || QEMU_BIN="qemu-aarch64-static" ;;
    *) echo "ERROR: Unsupported ARCH: $ARCH (expected armhf or arm64)" >&2; exit 1 ;;
esac

BASE_IMAGE_PATH="${BASE_IMAGE_PATH:-}"
BUNDLE_VERSION="${CLI_BUNDLE_VERSION:-${BUNDLE_VERSION:-1.0.0}}"
BUNDLE_ONLY="${BUNDLE_ONLY:-0}"
XZ_LEVEL="${XZ_LEVEL:-3}"
KEY_DIR="${KEY_DIR:-/keys}"
OUTPUT_DIR="${OUTPUT_DIR:-/work/dist}"
CACHE_DIR="${CACHE_DIR:-/work/.cache}"
GAP_SIZE_MB=8

WORK_DIR="/tmp/rpi-build"
MNT_BASE="/mnt/base"
MNT_SLOT="/mnt/slot"
MNT_BOOT="/mnt/ab-boot"
LOOPS=()

if [[ ! -f "$KEY_DIR/rauc.cert.pem" || ! -f "$KEY_DIR/rauc.key.pem" ]]; then
    echo "ERROR: RAUC signing keys not found in $KEY_DIR (expected rauc.cert.pem and rauc.key.pem)." >&2
    echo "Generate them first with: $TEMPLATE_DIR/scripts/generate-keys.sh" >&2
    exit 1
fi

ensure_loop_devices() {
    local i
    for i in $(seq 0 31); do
        [[ -e "/dev/loop${i}" ]] || mknod -m 660 "/dev/loop${i}" b 7 "${i}"
    done
}

attach_part() {
    local img="$1" part="$2" offset size loop_dev
    ensure_loop_devices
    read -r offset size < <(
        parted -m -s "$img" unit B print \
            | awk -F: -v n="$part" '$1 == n { gsub(/B/, "", $2); gsub(/B/, "", $4); print $2, $4 }'
    )
    if [[ -z "${offset:-}" || -z "${size:-}" ]]; then
        echo "ERROR: Could not locate partition $part in $img" >&2
        exit 1
    fi
    loop_dev="$(losetup --find --show --offset "$offset" --sizelimit "$size" "$img")"
    LOOPS+=("$loop_dev")
    echo "$loop_dev"
}

detach_all_loops() {
    local l
    for l in "${LOOPS[@]:-}"; do
        [[ -n "$l" ]] && losetup -d "$l" 2>/dev/null || true
    done
    LOOPS=()
}

cleanup() {
    set +e
    for target in \
        "$MNT_BASE/dev/pts" \
        "$MNT_BASE/dev" \
        "$MNT_BASE/proc" \
        "$MNT_BASE/sys" \
        "$MNT_BASE/boot/firmware" \
        "$MNT_BASE" \
        "$MNT_SLOT/dev/pts" \
        "$MNT_SLOT/dev" \
        "$MNT_SLOT/proc" \
        "$MNT_SLOT/sys" \
        "$MNT_SLOT" \
        "$MNT_BOOT"; do
        mountpoint -q "$target" && umount -lf "$target"
    done
    detach_all_loops
}
trap cleanup EXIT

mkdir -p "$WORK_DIR/bundle" "$WORK_DIR/fw" "$MNT_BASE" "$MNT_SLOT" "$MNT_BOOT" "$OUTPUT_DIR" "$CACHE_DIR"

# Compute deterministic cache key for the generic provisioned base rootfs
BASE_CACHE_KEY="$(
    {
        printf '%s\n' "${BASE_IMAGE_URL}" "${ARCH}" "${KERNEL_IMG}" "${INITRD_IMG:-initramfs}" "${DTB_GLOB}" "${ADMIN_USER}"
        sha256sum \
            "$TEMPLATE_DIR/image-builder/customize-chroot.sh" \
            "$TEMPLATE_DIR/scripts/appliance-boot-config.sh" \
            "$TEMPLATE_DIR/scripts/appliance-data-partition.sh" \
            "$TEMPLATE_DIR/scripts/appliance-dev-mode.sh"
        find "$TEMPLATE_DIR/overlay/etc" -type f | sort | xargs sha256sum
    } | sha256sum | cut -c1-12
)"
BASE_ROOTFS_TAR="$CACHE_DIR/base-rootfs-${ARCH}-${BASE_CACHE_KEY}.tar"
BASE_FW_TAR="$CACHE_DIR/base-fw-${ARCH}-${BASE_CACHE_KEY}.tar"

if [[ -n "$BASE_IMAGE_PATH" || ! -f "$BASE_ROOTFS_TAR" || ! -f "$BASE_FW_TAR" ]]; then
    if [[ -n "$BASE_IMAGE_PATH" ]]; then
        echo "==> Using local base image: $BASE_IMAGE_PATH"
        BASE_XZ="$BASE_IMAGE_PATH"
    else
        BASE_XZ="$CACHE_DIR/base.img.xz"
        if [[ ! -f "$BASE_XZ" ]]; then
            echo "==> Downloading base image: $BASE_IMAGE_URL"
            curl -fL --retry 3 -o "${BASE_XZ}.tmp" "$BASE_IMAGE_URL"
            mv "${BASE_XZ}.tmp" "$BASE_XZ"
        else
            echo "==> Using cached base image: $BASE_XZ"
        fi
    fi

    echo "==> Decompressing base image"
    xz -dc "$BASE_XZ" > "$WORK_DIR/base.img"

    echo "==> Mounting base image for generic base provisioning (cache key: ${BASE_CACHE_KEY})"
    BASE_P1="$(attach_part "$WORK_DIR/base.img" 1)"
    BASE_P2="$(attach_part "$WORK_DIR/base.img" 2)"
    mount "$BASE_P2" "$MNT_BASE"
    mount "$BASE_P1" "$MNT_BASE/boot/firmware"

    mount --bind /dev "$MNT_BASE/dev"
    mount --bind /dev/pts "$MNT_BASE/dev/pts"
    mount -t proc proc "$MNT_BASE/proc"
    mount -t sysfs sysfs "$MNT_BASE/sys"

    if [[ -n "$QEMU_BIN" ]]; then
        cp "/usr/bin/${QEMU_BIN}" "$MNT_BASE/usr/bin/${QEMU_BIN}"
    fi

    cat "$TEMPLATE_DIR/appliance.env" > "$MNT_BASE/tmp/appliance.env"
    if [[ "$TEMPLATE_DIR" != "/work" && -f /work/appliance.env ]]; then
        printf '\n' >> "$MNT_BASE/tmp/appliance.env"
        cat /work/appliance.env >> "$MNT_BASE/tmp/appliance.env"
    fi
    cp "$TEMPLATE_DIR/scripts/appliance-boot-config.sh" "$MNT_BASE/tmp/appliance-boot-config.sh"
    cp "$TEMPLATE_DIR/scripts/appliance-data-partition.sh" "$MNT_BASE/tmp/appliance-data-partition.sh"
    cp "$TEMPLATE_DIR/scripts/appliance-dev-mode.sh" "$MNT_BASE/tmp/appliance-dev-mode.sh"
    cp -r "$TEMPLATE_DIR/overlay" "$MNT_BASE/tmp/overlay"
    cp "$TEMPLATE_DIR/image-builder/customize-chroot.sh" "$MNT_BASE/tmp/customize-chroot.sh"
    chmod +x "$MNT_BASE/tmp/customize-chroot.sh"
    cp /etc/resolv.conf "$MNT_BASE/etc/resolv.conf"

    chroot "$MNT_BASE" /tmp/customize-chroot.sh base

    if [[ -n "$QEMU_BIN" ]]; then
        rm -f "$MNT_BASE/usr/bin/${QEMU_BIN}"
    fi
    rm -rf "$MNT_BASE/tmp/overlay" "$MNT_BASE/tmp/appliance.env" \
        "$MNT_BASE/tmp/appliance-boot-config.sh" "$MNT_BASE/tmp/appliance-data-partition.sh" \
        "$MNT_BASE/tmp/appliance-dev-mode.sh" "$MNT_BASE/tmp/customize-chroot.sh" \
        "$MNT_BASE/var/lib/apt/lists/"*
    umount -lf "$MNT_BASE/dev/pts" "$MNT_BASE/dev" "$MNT_BASE/proc" "$MNT_BASE/sys"

    # Extract Pi firmware files and DT overlays
    for fw in bootcode.bin start.elf start_cd.elf start4.elf start4cd.elf fixup.dat fixup_cd.dat fixup4.dat fixup4cd.dat ${DTB_GLOB}; do
        for path in "$MNT_BASE/boot/firmware/"$fw; do
            [[ -e "$path" ]] && cp "$path" "$WORK_DIR/fw/"
        done
    done
    if [[ -d "$MNT_BASE/boot/firmware/overlays" ]]; then
        cp -a "$MNT_BASE/boot/firmware/overlays" "$WORK_DIR/fw/"
    fi
    umount -lf "$MNT_BASE/boot/firmware"

    if [[ -z "$BASE_IMAGE_PATH" ]]; then
        echo "==> Saving provisioned base rootfs cache: $(basename "$BASE_ROOTFS_TAR")"
        tar --numeric-owner --one-file-system -cf "${BASE_ROOTFS_TAR}.tmp" -C "$MNT_BASE" .
        mv "${BASE_ROOTFS_TAR}.tmp" "$BASE_ROOTFS_TAR"
        tar --numeric-owner -cf "${BASE_FW_TAR}.tmp" -C "$WORK_DIR/fw" .
        mv "${BASE_FW_TAR}.tmp" "$BASE_FW_TAR"
    fi

    echo "==> Creating standalone ext4 rootfs image (${SLOT_SIZE_MB} MiB)"
    truncate -s "${SLOT_SIZE_MB}M" "$WORK_DIR/bundle/rootfs.ext4"
    mkfs.ext4 -q -F -m 0 -L rootfs "$WORK_DIR/bundle/rootfs.ext4"
    mount -o loop "$WORK_DIR/bundle/rootfs.ext4" "$MNT_SLOT"
    cp -ax "$MNT_BASE/." "$MNT_SLOT/"
    umount -lf "$MNT_BASE"
    detach_all_loops
else
    echo "==> Using cached provisioned base rootfs: $(basename "$BASE_ROOTFS_TAR")"
    tar --numeric-owner -xf "$BASE_FW_TAR" -C "$WORK_DIR/fw"

    echo "==> Creating standalone ext4 rootfs image (${SLOT_SIZE_MB} MiB) from cached base"
    ensure_loop_devices
    truncate -s "${SLOT_SIZE_MB}M" "$WORK_DIR/bundle/rootfs.ext4"
    mkfs.ext4 -q -F -m 0 -L rootfs "$WORK_DIR/bundle/rootfs.ext4"
    mount -o loop "$WORK_DIR/bundle/rootfs.ext4" "$MNT_SLOT"
    tar --numeric-owner -xf "$BASE_ROOTFS_TAR" -C "$MNT_SLOT"
fi

echo "==> Applying fast app layer inside chroot (${APP_NAME} v${BUNDLE_VERSION})"
mkdir -p "$MNT_SLOT/boot/firmware"
mount --bind /dev "$MNT_SLOT/dev"
mount --bind /dev/pts "$MNT_SLOT/dev/pts"
mount -t proc proc "$MNT_SLOT/proc"
mount -t sysfs sysfs "$MNT_SLOT/sys"

if [[ -n "$QEMU_BIN" ]]; then
    cp "/usr/bin/${QEMU_BIN}" "$MNT_SLOT/usr/bin/${QEMU_BIN}"
fi

cat "$TEMPLATE_DIR/appliance.env" > "$MNT_SLOT/tmp/appliance.env"
if [[ "$TEMPLATE_DIR" != "/work" && -f /work/appliance.env ]]; then
    printf '\n' >> "$MNT_SLOT/tmp/appliance.env"
    cat /work/appliance.env >> "$MNT_SLOT/tmp/appliance.env"
fi
printf '\nBUNDLE_VERSION=%s\n' "${BUNDLE_VERSION}" >> "$MNT_SLOT/tmp/appliance.env"

if [[ "$TEMPLATE_DIR" != "/work" && -d /work/overlay ]]; then
    cp -r /work/overlay "$MNT_SLOT/tmp/app-overlay"
fi
mkdir -p "$MNT_SLOT/tmp/app"
if [[ -d /work/app ]]; then
    cp -r /work/app/. "$MNT_SLOT/tmp/app/"
fi
if [[ -d /work/src ]]; then
    cp -r /work/src "$MNT_SLOT/tmp/src"
fi
chmod +x "$MNT_SLOT/tmp/app/install.sh" 2>/dev/null || true

cp "$KEY_DIR/rauc.cert.pem" "$MNT_SLOT/tmp/rauc.cert.pem"
cp "$TEMPLATE_DIR/image-builder/customize-chroot.sh" "$MNT_SLOT/tmp/customize-chroot.sh"
chmod +x "$MNT_SLOT/tmp/customize-chroot.sh"
rm -f "$MNT_SLOT/etc/resolv.conf"
cp /etc/resolv.conf "$MNT_SLOT/etc/resolv.conf"

chroot "$MNT_SLOT" /tmp/customize-chroot.sh app

if [[ -n "$QEMU_BIN" ]]; then
    rm -f "$MNT_SLOT/usr/bin/${QEMU_BIN}"
fi
rm -f "$MNT_SLOT/etc/resolv.conf" "$MNT_SLOT/etc/resolv.conf.orig"
ln -s /run/systemd/resolve/stub-resolv.conf "$MNT_SLOT/etc/resolv.conf"

umount -lf "$MNT_SLOT/dev/pts" "$MNT_SLOT/dev" "$MNT_SLOT/proc" "$MNT_SLOT/sys"
umount "$MNT_SLOT"

echo "==> Building signed RAUC OTA bundle: dist/${APP_NAME}-${BUNDLE_VERSION}.raucb"
cat > "$WORK_DIR/bundle/manifest.raucm" <<EOF
[update]
compatible=${RAUC_COMPATIBLE}
version=${BUNDLE_VERSION}

[bundle]
format=verity

[image.rootfs]
filename=rootfs.ext4
adaptive=block-hash-index
EOF

BUNDLE_OUT="$OUTPUT_DIR/${APP_NAME}-${BUNDLE_VERSION}.raucb"
rm -f "$BUNDLE_OUT"
rauc bundle \
    --cert="$KEY_DIR/rauc.cert.pem" \
    --key="$KEY_DIR/rauc.key.pem" \
    "$WORK_DIR/bundle" \
    "$BUNDLE_OUT"
(cd "$OUTPUT_DIR" && sha256sum "$(basename "$BUNDLE_OUT")" > "$(basename "$BUNDLE_OUT").sha256")

if [[ "${BUNDLE_ONLY}" == "1" ]]; then
    cleanup
    echo "==> Build complete (BUNDLE_ONLY=1)!"
    echo "    RAUC bundle:   $BUNDLE_OUT"
    exit 0
fi

echo "==> Assembling flashable A/B SD card image (8 MiB U-Boot env gap + p1 FAT32 + p2 Slot A + p3 Slot B)"
TOTAL_MB=$((GAP_SIZE_MB + BOOT_SIZE_MB + SLOT_SIZE_MB + SLOT_SIZE_MB + 8))
AB_IMG="$WORK_DIR/${APP_NAME}-ab.img"
truncate -s "${TOTAL_MB}M" "$AB_IMG"

BOOT_END=$((GAP_SIZE_MB + BOOT_SIZE_MB))
SLOTA_END=$((BOOT_END + SLOT_SIZE_MB))
SLOTB_END=$((SLOTA_END + SLOT_SIZE_MB))

parted -s "$AB_IMG" \
    mklabel msdos \
    mkpart primary fat32 "${GAP_SIZE_MB}MiB" "${BOOT_END}MiB" \
    mkpart primary ext4 "${BOOT_END}MiB" "${SLOTA_END}MiB" \
    mkpart primary ext4 "${SLOTA_END}MiB" "${SLOTB_END}MiB" \
    set 1 boot on

AB_P1="$(attach_part "$AB_IMG" 1)"
AB_P2="$(attach_part "$AB_IMG" 2)"
AB_P3="$(attach_part "$AB_IMG" 3)"
mkfs.vfat -F 32 -n bootfs "$AB_P1" >/dev/null
mkfs.ext4 -q -F -L rootfs_b "$AB_P3"

echo "==> Populating p1 (FAT32 boot/config) with Pi firmware, U-Boot, boot.scr, and templates"
mount "$AB_P1" "$MNT_BOOT"
cp -a "$WORK_DIR/fw/." "$MNT_BOOT/"
cp /opt/uboot/u-boot.bin "$MNT_BOOT/u-boot.bin"
if [[ -f "$TEMPLATE_DIR/image-builder/uboot/boot.cmd" ]]; then
    MKIMAGE_ARCH="arm"
    [[ "$ARCH" == "arm64" ]] && MKIMAGE_ARCH="arm64"
    mkimage -A "$MKIMAGE_ARCH" -T script -C none -n "RAUC A/B Boot" \
        -d "$TEMPLATE_DIR/image-builder/uboot/boot.cmd" "$MNT_BOOT/boot.scr" >/dev/null
else
    cp /opt/uboot/boot.scr "$MNT_BOOT/boot.scr"
fi
cp -r "$TEMPLATE_DIR/overlay/boot/firmware/." "$MNT_BOOT/"
if [[ "$TEMPLATE_DIR" != "/work" && -d /work/overlay/boot/firmware ]]; then
    cp -r /work/overlay/boot/firmware/. "$MNT_BOOT/"
fi
if [[ "$ARCH" == "arm64" ]] && ! grep -q '^arm_64bit=1' "$MNT_BOOT/config.txt"; then
    sed -i '1i arm_64bit=1' "$MNT_BOOT/config.txt"
fi
umount "$MNT_BOOT"

echo "==> Writing Slot A (p2) from rootfs.ext4"
dd if="$WORK_DIR/bundle/rootfs.ext4" of="$AB_P2" bs=4M status=none
sync

cleanup

IMG_OUT="$OUTPUT_DIR/${APP_NAME}-ab.img.xz"
echo "==> Compressing final A/B SD card image (xz -${XZ_LEVEL}): $IMG_OUT"
xz -T0 "-${XZ_LEVEL}" -c "$AB_IMG" > "$IMG_OUT"
(cd "$OUTPUT_DIR" && sha256sum "$(basename "$IMG_OUT")" > "$(basename "$IMG_OUT").sha256")

echo "==> Build complete!"
echo "    SD card image: $IMG_OUT"
echo "    RAUC bundle:   $BUNDLE_OUT"
