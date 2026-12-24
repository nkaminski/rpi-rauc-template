#!/usr/bin/env bash
# Application installation hook — executed inside the ARM chroot during build.
# Customize this script to install your packages, copy your app, and enable services.
set -euo pipefail

echo "==> [app/install.sh] Running application provisioning hook"

# Example: install Debian packages required by your appliance
# apt-get install -y --no-install-recommends python3-paho-mqtt

# Example: install your application files from /tmp/app/
# cp -r /tmp/app/my_app /opt/my_app

# Example: install and enable your systemd service
# cp /tmp/app/my-app.service /etc/systemd/system/my-app.service
# systemctl enable my-app.service

echo "==> [app/install.sh] No-op template hook complete (customize app/install.sh)"
