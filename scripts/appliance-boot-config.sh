#!/bin/sh
# Apply FAT32 hostname, Netplan config, and SSH keys before networking and sshd start.
set -eu

if [ -f /boot/firmware/hostname ]; then
    NEW_HOSTNAME="$(tr -d '\r' < /boot/firmware/hostname | awk 'NF && $1 !~ /^#/ { print $1; exit }')"
    case "$NEW_HOSTNAME" in
        ''|*[!a-zA-Z0-9.-]*) ;;
        *)
            printf '%s\n' "$NEW_HOSTNAME" > /etc/hostname
            if grep -q '^127\.0\.1\.1[[:space:]]' /etc/hosts 2>/dev/null; then
                sed -i "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1\t${NEW_HOSTNAME}/" /etc/hosts
            else
                printf '127.0.1.1\t%s\n' "$NEW_HOSTNAME" >> /etc/hosts
            fi
            hostname -F /etc/hostname
            ;;
    esac
fi

mkdir -p /run/netplan /run/appliance-ssh

if [ -f /boot/firmware/network.yaml ]; then
    tr -d '\r' < /boot/firmware/network.yaml > /run/netplan/99-appliance.yaml
elif [ -f /boot/firmware/network-config ]; then
    tr -d '\r' < /boot/firmware/network-config > /run/netplan/99-appliance.yaml
else
    printf 'network:\n  version: 2\n  renderer: networkd\n  ethernets:\n    eth0:\n      dhcp4: true\n      dhcp-identifier: mac\n' \
        > /run/netplan/99-appliance.yaml
fi
chmod 0600 /run/netplan/99-appliance.yaml
if ! command -v NetworkManager >/dev/null 2>&1; then
    sed -i 's/^[[:space:]]*renderer:[[:space:]]*NetworkManager[[:space:]]*$/  renderer: networkd/' /run/netplan/99-appliance.yaml
fi
if [ -x /usr/lib/netplan/generate ]; then
    /usr/lib/netplan/generate
else
    netplan generate
fi

chmod 0755 /run/appliance-ssh
if [ -f /boot/firmware/authorized_keys ]; then
    tr -d '\r' < /boot/firmware/authorized_keys > /run/appliance-ssh/authorized_keys
else
    : > /run/appliance-ssh/authorized_keys
fi
chmod 0644 /run/appliance-ssh/authorized_keys

HOST_KEY_DIR="/boot/firmware/ssh-host-keys"
if [ -f "$HOST_KEY_DIR/ssh_host_ed25519_key" ] && [ -f "$HOST_KEY_DIR/ssh_host_ecdsa_key" ]; then
    cp "$HOST_KEY_DIR/ssh_host_ed25519_key" "$HOST_KEY_DIR/ssh_host_ed25519_key.pub" \
       "$HOST_KEY_DIR/ssh_host_ecdsa_key" "$HOST_KEY_DIR/ssh_host_ecdsa_key.pub" \
       /run/appliance-ssh/
else
    ssh-keygen -q -t ed25519 -N "" -f /run/appliance-ssh/ssh_host_ed25519_key
    ssh-keygen -q -t ecdsa -b 256 -N "" -f /run/appliance-ssh/ssh_host_ecdsa_key
    if mount -o remount,rw /boot/firmware 2>/dev/null; then
        mkdir -p "$HOST_KEY_DIR"
        cp /run/appliance-ssh/ssh_host_ed25519_key /run/appliance-ssh/ssh_host_ed25519_key.pub \
           /run/appliance-ssh/ssh_host_ecdsa_key /run/appliance-ssh/ssh_host_ecdsa_key.pub \
           "$HOST_KEY_DIR/"
        sync
        mount -o remount,ro /boot/firmware || true
    fi
fi
chmod 0600 /run/appliance-ssh/ssh_host_ed25519_key /run/appliance-ssh/ssh_host_ecdsa_key
chmod 0644 /run/appliance-ssh/ssh_host_ed25519_key.pub /run/appliance-ssh/ssh_host_ecdsa_key.pub

if grep -qw 'overlayroot=disabled' /proc/cmdline 2>/dev/null; then
    mount -o remount,rw /boot/firmware || true
fi
