#!/bin/sh
# Copy FAT32 Netplan config and SSH keys to /run before networking and sshd start.
set -eu

mkdir -p /run/netplan /run/appliance-ssh

if [ -f /boot/firmware/network.yaml ]; then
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
