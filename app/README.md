# Application Directory

Place your application source code, binaries, systemd unit files, and optional FAT32 config templates here, then install them from `install.sh`.

`install.sh` runs inside the ARM chroot during image build as `root`, after the base OS, RAUC, U-Boot tools, and hardened SSH have been installed and before OverlayFS initramfs generation.
