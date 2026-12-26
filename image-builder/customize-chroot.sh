#!/usr/bin/env bash
# Runs INSIDE the ARM chroot to provision base appliance OS, RAUC, U-Boot tools,
# hardened SSH, OverlayFS initramfs, and your custom app/install.sh hook.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
source /tmp/appliance.env

echo "==> Configuring hostname (${HOSTNAME})"
echo "${HOSTNAME}" > /etc/hostname
sed -i "s/127\.0\.1\.1.*/127.0.1.1\t${HOSTNAME}/" /etc/hosts || true

echo "==> Installing base appliance packages"
apt-get update
apt-get install -y --no-install-recommends \
    initramfs-tools \
    libubootenv-tool \
    netplan.io \
    openssh-server \
    rauc \
    u-boot-tools

echo "==> Creating key-only SSH management user (${ADMIN_USER})"
if ! id -u "${ADMIN_USER}" >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,gpio,systemd-journal "${ADMIN_USER}"
fi
passwd -l "${ADMIN_USER}"
echo "${ADMIN_USER} ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/010-${ADMIN_USER}-nopasswd"
chmod 0440 "/etc/sudoers.d/010-${ADMIN_USER}-nopasswd"

if [[ "${ADMIN_USER}" != "pi" ]] && id -u pi >/dev/null 2>&1; then
    userdel -r pi || true
fi

echo "==> Installing generic early-boot helper, dev-mode toggle, and system configs"
install -m 0755 /tmp/appliance-boot-config.sh /usr/local/sbin/appliance-boot-config
install -m 0755 /tmp/appliance-dev-mode.sh /usr/local/sbin/appliance-dev-mode
cp -r /tmp/overlay/etc/* /etc/

sed "s|__RAUC_COMPATIBLE__|${RAUC_COMPATIBLE}|g" \
    /etc/rauc/system.conf.tmpl > /etc/rauc/system.conf
rm -f /etc/rauc/system.conf.tmpl

sed "s|__ADMIN_USER__|${ADMIN_USER}|g" \
    /etc/ssh/sshd_config.d/99-appliance.conf.tmpl > /etc/ssh/sshd_config.d/99-appliance.conf
rm -f /etc/ssh/sshd_config.d/99-appliance.conf.tmpl

sed "s|__HEALTHCHECK_UNIT__|${HEALTHCHECK_UNIT}|g" \
    /etc/systemd/system/appliance-rauc-good.service.tmpl > /etc/systemd/system/appliance-rauc-good.service
rm -f /etc/systemd/system/appliance-rauc-good.service.tmpl

cp /tmp/rauc.cert.pem /etc/rauc/keyring.pem
chmod 0644 /etc/rauc/keyring.pem

if ! grep -q "^Include /etc/ssh/sshd_config.d/\*\.conf" /etc/ssh/sshd_config; then
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

echo "==> Generating stable SSH host keys baked into immutable root"
rm -f /etc/ssh/ssh_host_*
ssh-keygen -A

echo "==> Configuring slot-independent /etc/fstab (read-only /boot/firmware)"
cat > /etc/fstab <<'EOF'
proc            /proc           proc    defaults          0       0
/dev/mmcblk0p1  /boot/firmware  vfat    defaults,ro,nofail 0      2
EOF

echo "==> Disabling non-essential services and swap"
systemctl mask \
    apt-daily.timer \
    apt-daily-upgrade.timer \
    bluetooth.service \
    dphys-swapfile.service \
    hciuart.service \
    man-db.timer \
    ModemManager.service \
    triggerhappy.service \
    wpa_supplicant.service \
    || true

systemctl enable \
    ssh.service \
    appliance-boot-config.service \
    appliance-rauc-good.service

if [[ -x /tmp/app/install.sh ]]; then
    /tmp/app/install.sh
fi

ARCH="${ARCH:-armhf}"
echo "==> Enabling OverlayFS initramfs and packaging kernel + /boot/uInitrd (${ARCH})"
# Prune unused kernel initrds before enable_overlayfs so update-initramfs only rebuilds our target kernel
TARGET_SUFFIX=""
case "${INITRD_IMG:-initramfs}" in
    initramfs)      TARGET_SUFFIX="-v6" ;;
    initramfs7)     TARGET_SUFFIX="-v7" ;;
    initramfs7l)    TARGET_SUFFIX="-v7l" ;;
    initramfs8)     TARGET_SUFFIX="-v8" ;;
    initramfs_2712) TARGET_SUFFIX="-2712" ;;
esac
if [[ -n "$TARGET_SUFFIX" ]] && compgen -G "/boot/initrd.img-*${TARGET_SUFFIX}" >/dev/null; then
    for initrd in /boot/initrd.img-*; do
        [[ "$initrd" == *"$TARGET_SUFFIX" ]] || rm -f "$initrd"
    done
fi
raspi-config nonint enable_overlayfs

if [[ ! -f "/boot/firmware/${KERNEL_IMG}" ]]; then
    echo "ERROR: /boot/firmware/${KERNEL_IMG} not found" >&2
    exit 1
fi

if [[ "${ARCH}" == "arm64" ]]; then
    # Raspberry Pi OS ships kernel8.img gzip-compressed; U-Boot booti requires raw Image
    if gzip -t "/boot/firmware/${KERNEL_IMG}" 2>/dev/null; then
        gzip -dc "/boot/firmware/${KERNEL_IMG}" > /boot/Image
    else
        cp "/boot/firmware/${KERNEL_IMG}" /boot/Image
    fi
    MKIMAGE_ARCH="arm64"
else
    cp "/boot/firmware/${KERNEL_IMG}" /boot/zImage
    MKIMAGE_ARCH="arm"
fi

INITRD_SRC=""
for candidate in "/boot/firmware/${INITRD_IMG:-initramfs}" /boot/firmware/initramfs* /boot/initrd.img-*; do
    if [[ -f "$candidate" ]]; then
        INITRD_SRC="$candidate"
        break
    fi
done
if [[ -z "$INITRD_SRC" ]]; then
    echo "ERROR: No initramfs found after enabling OverlayFS" >&2
    exit 1
fi
mkimage -A "${MKIMAGE_ARCH}" -O linux -T ramdisk -C none -n "OverlayFS Initrd" -d "$INITRD_SRC" /boot/uInitrd

echo "==> Cleaning up caches and temporary files"
apt-get autoremove -y --purge
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/app /tmp/src /tmp/overlay /tmp/appliance.env \
    /tmp/appliance-boot-config.sh /tmp/appliance-dev-mode.sh /tmp/rauc.cert.pem /tmp/customize-chroot.sh

echo "==> Chroot provisioning complete"
