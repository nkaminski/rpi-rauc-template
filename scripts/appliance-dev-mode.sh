#!/bin/sh
# Toggle Developer Mode via redundant U-Boot env (DEV_MODE=1 disables OverlayFS
# and remounts /boot/firmware read-write on the active RAUC slot).
set -eu

usage() {
    echo "Usage: $0 {enable|disable|status}" >&2
    exit 1
}

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "ERROR: Must be run as root (use sudo)." >&2
        exit 1
    fi
}

cmd="${1:-status}"
case "$cmd" in
    enable)
        require_root
        fw_setenv DEV_MODE 1
        echo "Developer mode enabled for next boot (mutable /, rw /boot/firmware, HDMI stays on). Rebooting..."
        exec systemctl reboot
        ;;
    disable)
        require_root
        fw_setenv DEV_MODE 0
        echo "Developer mode disabled (returning to immutable OverlayFS + ro /boot/firmware). Rebooting..."
        exec systemctl reboot
        ;;
    status)
        if grep -qw 'overlayroot=disabled' /proc/cmdline 2>/dev/null; then
            echo "Current boot:  DEVELOPER MODE (mutable rootfs)"
        else
            echo "Current boot:  IMMUTABLE (OverlayFS)"
        fi
        next_val="$(fw_printenv -n DEV_MODE 2>/dev/null || echo 0)"
        if [ "$next_val" = "1" ]; then
            echo "Next boot:     DEVELOPER MODE (DEV_MODE=1)"
        else
            echo "Next boot:     IMMUTABLE (DEV_MODE=0)"
        fi
        ;;
    *)
        usage
        ;;
esac
