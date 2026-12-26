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

if [ -f /boot/firmware/network-config ]; then
    tr -d '\r' < /boot/firmware/network-config > /run/netplan/99-appliance.yaml
elif [ -f /boot/firmware/network.yaml ]; then
    tr -d '\r' < /boot/firmware/network.yaml > /run/netplan/99-appliance.yaml
else
    printf 'network:\n  version: 2\n  renderer: NetworkManager\n  ethernets:\n    eth0:\n      dhcp4: true\n' \
        > /run/netplan/99-appliance.yaml
fi
chmod 0600 /run/netplan/99-appliance.yaml
netplan generate

chmod 0755 /run/appliance-ssh
if [ -f /boot/firmware/authorized_keys ]; then
    tr -d '\r' < /boot/firmware/authorized_keys > /run/appliance-ssh/authorized_keys
else
    : > /run/appliance-ssh/authorized_keys
fi
chmod 0644 /run/appliance-ssh/authorized_keys

if grep -qw 'overlayroot=disabled' /proc/cmdline 2>/dev/null; then
    mount -o remount,rw /boot/firmware || true
fi
