#!/bin/sh
# Auto-create and mount persistent /data (p4) in any remaining SD card space (>= 128 MiB).
set -eu

DISK="/dev/mmcblk0"
PART="/dev/mmcblk0p4"
MOUNT_POINT="/data"
MIN_SECTORS=262144 # 128 MiB (512-byte sectors)

if [ ! -b "$PART" ]; then
    [ -f /sys/block/mmcblk0/size ] || exit 0
    [ -f /sys/block/mmcblk0/mmcblk0p3/start ] || exit 0
    [ -f /sys/block/mmcblk0/mmcblk0p3/size ] || exit 0

    DISK_SECTORS="$(cat /sys/block/mmcblk0/size)"
    P3_START="$(cat /sys/block/mmcblk0/mmcblk0p3/start)"
    P3_SIZE="$(cat /sys/block/mmcblk0/mmcblk0p3/size)"
    P4_START=$(( ((P3_START + P3_SIZE + 2047) / 2048) * 2048 ))
    FREE_SECTORS=$((DISK_SECTORS - P4_START))

    if [ "$FREE_SECTORS" -lt "$MIN_SECTORS" ]; then
        exit 0
    fi

    printf '%s,+,83\n' "$P4_START" | sfdisk --append --no-reread "$DISK" >/dev/null
    partx -a "$DISK" 2>/dev/null || true
    udevadm settle --timeout=5 2>/dev/null || true

    [ -b "$PART" ] || exit 0
    mkfs.ext4 -q -F -L data "$PART"
fi

mkdir -p "$MOUNT_POINT"
if ! mountpoint -q "$MOUNT_POINT"; then
    e2fsck -p "$PART" >/dev/null 2>&1 || true
    mount -t ext4 -o noatime,errors=remount-ro "$PART" "$MOUNT_POINT"
fi
