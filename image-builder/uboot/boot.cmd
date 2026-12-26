# Generic U-Boot RAUC A/B boot script for Raspberry Pi (32-bit armhf and 64-bit arm64)
# Compiled to boot.scr via: mkimage -A arm|arm64 -T script -C none -d boot.cmd boot.scr

test -n "${BOOT_ORDER}" || setenv BOOT_ORDER "A B"
test -n "${BOOT_A_LEFT}" || setenv BOOT_A_LEFT 3
test -n "${BOOT_B_LEFT}" || setenv BOOT_B_LEFT 3

setenv rauc_slot ""
setenv rootpart ""
setenv rootdev ""

for BOOT_SLOT in "${BOOT_ORDER}"; do
    if test "x${rauc_slot}" != "x"; then
        # Slot already selected
    elif test "x${BOOT_SLOT}" = "xA"; then
        if test 0x${BOOT_A_LEFT} -gt 0; then
            if test -e mmc 0:2 /boot/Image || test -e mmc 0:2 /boot/zImage; then
                setexpr BOOT_A_LEFT ${BOOT_A_LEFT} - 1
                echo "RAUC: Booting slot A (${BOOT_A_LEFT} attempts remaining)"
                setenv rauc_slot "A"
                setenv rootpart "2"
                setenv rootdev "/dev/mmcblk0p2"
            else
                echo "RAUC: Skipping empty slot A"
                setenv BOOT_A_LEFT 0
            fi
        fi
    elif test "x${BOOT_SLOT}" = "xB"; then
        if test 0x${BOOT_B_LEFT} -gt 0; then
            if test -e mmc 0:3 /boot/Image || test -e mmc 0:3 /boot/zImage; then
                setexpr BOOT_B_LEFT ${BOOT_B_LEFT} - 1
                echo "RAUC: Booting slot B (${BOOT_B_LEFT} attempts remaining)"
                setenv rauc_slot "B"
                setenv rootpart "3"
                setenv rootdev "/dev/mmcblk0p3"
            else
                echo "RAUC: Skipping empty slot B"
                setenv BOOT_B_LEFT 0
            fi
        fi
    fi
done

if test -n "${rauc_slot}"; then
    saveenv
else
    echo "RAUC: No valid slot found; resetting boot attempts and rebooting"
    setenv BOOT_A_LEFT 3
    setenv BOOT_B_LEFT 3
    saveenv
    reset
fi

if test "x${DEV_MODE}" = "x1"; then
    echo "WARNING: Booting in DEVELOPER MODE (mutable rootfs, OverlayFS disabled)"
    setenv overlay_arg "overlayroot=disabled"
else
    setenv overlay_arg "overlayroot=tmpfs"
fi

setenv bootargs "console=serial0,115200 console=tty1 root=${rootdev} rootfstype=ext4 fsck.repair=yes rootwait audit=0 cfg80211.ieee80211_regdom=US ${overlay_arg} rauc.slot=${rauc_slot}"

# Allow bootz/booti to relocate the firmware-prepared FDT and initrd to safe high RAM.
# On Pi 1 (armhf), start.elf places the ~30 KiB DTB at 0x100; leaving fdt_high=ffffffff
# causes the ARM32 zImage decompressor's page tables (0x4000-0x8000) to overwrite it.
setenv fdt_high
setenv initrd_high

# Boot using ${fdt_addr} prepared by Raspberry Pi start.elf (preserves config.txt dtparams)
echo "RAUC: Loading kernel and initrd from mmc 0:${rootpart} (fdt=${fdt_addr})"
if test -e mmc 0:${rootpart} /boot/Image; then
    ext4load mmc 0:${rootpart} ${kernel_addr_r} /boot/Image && ext4load mmc 0:${rootpart} ${ramdisk_addr_r} /boot/uInitrd && booti ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr}
elif test -e mmc 0:${rootpart} /boot/zImage; then
    ext4load mmc 0:${rootpart} ${kernel_addr_r} /boot/zImage && ext4load mmc 0:${rootpart} ${ramdisk_addr_r} /boot/uInitrd && bootz ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr}
fi

echo "RAUC: Boot failed for slot ${rauc_slot}; resetting"
reset
