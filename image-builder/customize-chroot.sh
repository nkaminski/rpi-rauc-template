#!/usr/bin/env bash
# Runs INSIDE the ARM chroot to provision base appliance OS, RAUC, U-Boot tools,
# hardened SSH, OverlayFS initramfs, and your custom app/install.sh hook.
# Modes: base | app | all (default: all)
set -euo pipefail

MODE="${1:-all}"
export DEBIAN_FRONTEND=noninteractive
# shellcheck source=/dev/null
source /tmp/appliance.env

run_base() {
    echo "==> [base] Configuring dpkg exclusions (skip non-English locales)"
    mkdir -p /etc/dpkg/dpkg.cfg.d
    cp /tmp/overlay/etc/dpkg/dpkg.cfg.d/01-nolocale /etc/dpkg/dpkg.cfg.d/01-nolocale

    echo "==> [base] Updating package lists and upgrading installed packages"
    apt-get update
    apt-get upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold"

    echo "==> [base] Configuring en_US.UTF-8 locale and US keymap"
    if [[ -f /etc/locale.gen ]]; then
        sed -i 's/^# *en_US\.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
        locale-gen en_US.UTF-8 >/dev/null 2>&1 || true
        printf 'LANG=en_US.UTF-8\n' > /etc/default/locale
    fi
    if [[ -f /etc/default/keyboard ]]; then
        sed -i 's/^XKBLAYOUT=.*/XKBLAYOUT="us"/' /etc/default/keyboard
    fi

    # Prune non-target initramfs and kernel modules early so dpkg triggers only rebuild the active flavor
    TARGET_KVER_GLOB=""
    case "${KERNEL_IMG:-kernel.img}" in
        kernel.img)      TARGET_KVER_GLOB="*-rpi-v6" ;;
        kernel7.img)     TARGET_KVER_GLOB="*-rpi-v7" ;;
        kernel7l.img)    TARGET_KVER_GLOB="*-rpi-v7l" ;;
        kernel8.img)     TARGET_KVER_GLOB="*-rpi-v8" ;;
        kernel_2712.img) TARGET_KVER_GLOB="*-rpi-2712" ;;
    esac
    if [[ -n "$TARGET_KVER_GLOB" ]] && compgen -G "/boot/initrd.img-${TARGET_KVER_GLOB}" >/dev/null; then
        for entry in /boot/initrd.img-*; do
            kver="${entry#/boot/initrd.img-}"
            # shellcheck disable=SC2053
            if [[ "$kver" != $TARGET_KVER_GLOB ]]; then
                rm -f "$entry"
            fi
        done
    fi
    if [[ -n "$TARGET_KVER_GLOB" ]] && compgen -G "/lib/modules/${TARGET_KVER_GLOB}" >/dev/null; then
        for moddir in /lib/modules/*; do
            kver="$(basename "$moddir")"
            # shellcheck disable=SC2053
            if [[ "$kver" != $TARGET_KVER_GLOB ]]; then
                rm -rf "$moddir"
            fi
        done
    fi

    echo "==> [base] Installing base appliance packages"
    apt-get install -y --no-install-recommends \
        initramfs-tools \
        libubootenv-tool \
        netplan.io \
        openssh-server \
        overlayroot \
        raspberrypi-sys-mods \
        rauc \
        rauc-service \
        systemd-resolved \
        u-boot-tools

    echo "==> [base] Removing desktop/first-boot packages unnecessary on immutable appliances"
    PURGE_PKGS=(
        apparmor
        bluez
        cloud-init
        dphys-swapfile
        man-db
        modemmanager
        network-manager
        rpi-cloud-init-mods
        triggerhappy
        userconf-pi
    )
    if [[ "${ARCH:-armhf}" == "armhf" ]]; then
        PURGE_PKGS+=(rpi-eeprom)
    fi
    apt-get purge -y --auto-remove "${PURGE_PKGS[@]}" || true
    rm -f /etc/ssh/sshd_config.d/rename_user.conf \
        /etc/cron.d/e2scrub_all \
        /etc/cron.daily/apt-compat \
        /etc/cron.daily/dpkg \
        /etc/cron.daily/man-db \
        /etc/cron.weekly/man-db

    echo "==> [base] Creating key-only SSH management user (${ADMIN_USER})"
    if ! id -u "${ADMIN_USER}" >/dev/null 2>&1; then
        useradd -m -s /bin/bash -G sudo,gpio,systemd-journal "${ADMIN_USER}"
    fi
    passwd -l "${ADMIN_USER}"
    echo "${ADMIN_USER} ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/010-${ADMIN_USER}-nopasswd"
    chmod 0440 "/etc/sudoers.d/010-${ADMIN_USER}-nopasswd"

    if [[ "${ADMIN_USER}" != "pi" ]] && id -u pi >/dev/null 2>&1; then
        userdel -r pi || true
    fi

    echo "==> [base] Installing generic early-boot helper, data partition helper, dev-mode toggle, and template configs"
    install -m 0755 /tmp/appliance-boot-config.sh /usr/local/sbin/appliance-boot-config
    install -m 0755 /tmp/appliance-data-partition.sh /usr/local/sbin/appliance-data-partition
    install -m 0755 /tmp/appliance-dev-mode.sh /usr/local/sbin/appliance-dev-mode
    mkdir -p /data
    cp -r /tmp/overlay/etc/* /etc/

    if ! grep -q "^Include /etc/ssh/sshd_config.d/\*\.conf" /etc/ssh/sshd_config; then
        sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    fi

    echo "==> [base] Removing shared SSH host keys (generated once per device on first boot)"
    rm -f /etc/ssh/ssh_host_*

    echo "==> [base] Configuring slot-independent /etc/fstab (read-only /boot/firmware)"
    cat > /etc/fstab <<'EOF'
proc            /proc           proc    defaults          0       0
/dev/mmcblk0p1  /boot/firmware  vfat    defaults,ro,nofail 0      2
EOF

    echo "==> [base] Disabling non-essential services and timers"
    systemctl mask \
        apt-daily.timer \
        apt-daily-upgrade.timer \
        dpkg-db-backup.timer \
        e2scrub_all.timer \
        e2scrub_reap.service \
        fstrim.timer \
        ldconfig.service \
        nftables.service \
        paxctld.service \
        regenerate_ssh_host_keys.service \
        rpi-eeprom-update.service \
        rpi-resize-swap-file.service \
        rpi-resize.service \
        rpi-usb-gadget-ics.service \
        rsync.service \
        sshd-keygen.service \
        sshswitch.service \
        systemd-binfmt.service \
        systemd-confext.service \
        systemd-fsck-root.service \
        systemd-growfs-root.service \
        systemd-pstore.service \
        systemd-sysext.service \
        systemd-sysext.socket \
        udisks2.service \
        wpa_supplicant.service \
        || true

    systemctl enable \
        rauc.service \
        ssh.service \
        systemd-networkd.service \
        systemd-networkd-wait-online.service \
        systemd-resolved.service \
        appliance-boot-config.service \
        appliance-data-partition.service

    ARCH="${ARCH:-armhf}"
    echo "==> [base] Packaging kernel + OverlayFS /boot/uInitrd (${ARCH})"
    update-initramfs -u -k all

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

    echo "==> [base] Pruning pre-installed non-English locales and cleaning caches"
    find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
    apt-get autoremove -y --purge
    apt-get clean
}

run_app() {
    echo "==> [app] Configuring hostname (${HOSTNAME}), login banner, and app overlays"
    echo "${HOSTNAME}" > /etc/hostname
    sed -i "s/127\.0\.1\.1.*/127.0.1.1\t${HOSTNAME}/" /etc/hosts || true
    printf '%s (%s) v%s\n' "${APP_NAME}" "${RAUC_COMPATIBLE}" "${BUNDLE_VERSION:-1.0.0}" > /etc/motd
    printf '%s (%s) v%s — \\n \\l\n\n' "${APP_NAME}" "${RAUC_COMPATIBLE}" "${BUNDLE_VERSION:-1.0.0}" > /etc/issue

    if [[ -d /tmp/app-overlay/etc ]]; then
        cp -r /tmp/app-overlay/etc/* /etc/
    fi

    sed "s|__RAUC_COMPATIBLE__|${RAUC_COMPATIBLE}|g" \
        /etc/rauc/system.conf.tmpl > /etc/rauc/system.conf
    rm -f /etc/rauc/system.conf.tmpl

    sed "s|__ADMIN_USER__|${ADMIN_USER}|g" \
        /etc/ssh/sshd_config.d/99-appliance.conf.tmpl > /etc/ssh/sshd_config.d/99-appliance.conf
    rm -f /etc/ssh/sshd_config.d/99-appliance.conf.tmpl

    sed "s|__ADMIN_USER__|${ADMIN_USER}|g" \
        /etc/systemd/system/getty@tty1.service.d/autologin.conf.tmpl > /etc/systemd/system/getty@tty1.service.d/autologin.conf
    rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf.tmpl

    sed "s|__HEALTHCHECK_UNIT__|${HEALTHCHECK_UNIT}|g" \
        /etc/systemd/system/appliance-rauc-good.service.tmpl > /etc/systemd/system/appliance-rauc-good.service
    rm -f /etc/systemd/system/appliance-rauc-good.service.tmpl
    systemctl enable appliance-rauc-good.service

    if [[ -z "${RUNTIME_WATCHDOG_SEC:-}" ]]; then
        if [[ "${KERNEL_IMG:-kernel.img}" == "kernel.img" ]]; then
            RUNTIME_WATCHDOG_SEC="off"
        else
            RUNTIME_WATCHDOG_SEC="14s"
        fi
    fi
    sed -i "s|__RUNTIME_WATCHDOG_SEC__|${RUNTIME_WATCHDOG_SEC}|g" \
        /etc/systemd/system.conf.d/watchdog.conf

    cp /tmp/rauc.cert.pem /etc/rauc/keyring.pem
    chmod 0644 /etc/rauc/keyring.pem

    if [[ -x /tmp/app/install.sh ]]; then
        if grep -q 'apt-get' /tmp/app/install.sh && [[ ! -d /var/lib/apt/lists || -z "$(ls -A /var/lib/apt/lists 2>/dev/null)" ]]; then
            apt-get update
        fi
        /tmp/app/install.sh
    fi

    echo "==> [app] Refreshing dynamic linker cache and cleaning temporary files"
    ldconfig
    apt-get clean
    rm -rf /var/lib/apt/lists/* /tmp/app /tmp/src /tmp/overlay /tmp/app-overlay /tmp/appliance.env \
        /tmp/appliance-boot-config.sh /tmp/appliance-dev-mode.sh /tmp/rauc.cert.pem /tmp/customize-chroot.sh

    echo "==> Chroot provisioning complete"
}

case "$MODE" in
    base) run_base ;;
    app)  run_app ;;
    all)  run_base; run_app ;;
    *)    echo "ERROR: Unknown mode: $MODE (expected base|app|all)" >&2; exit 1 ;;
esac
