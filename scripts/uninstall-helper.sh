#!/bin/bash
set -e

echo "=== Uninstalling Magpulse Helper ==="

sudo -n /usr/local/bin/aclc 0 2>/dev/null || true

sudo rm -f /usr/local/bin/magpulse-daemon /usr/local/bin/aclc /usr/local/bin/aclc-pulse
sudo rm -f /etc/sudoers.d/magpulse /etc/sudoers.d/aclc

pkill -x magpulse-daemon 2>/dev/null || true
pkill -x aclc-pulse 2>/dev/null || true

echo "=== Magpulse helper successfully uninstalled! ==="

