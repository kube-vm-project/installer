#!/bin/sh
# kube-vm package pre-install script (deb: install|upgrade, rpm: 1|2).
set -e

if [ -f /var/lib/kube-vm-installer/receipt ]; then
    echo "error: kube-vm was installed with install.sh; remove that installation first:" >&2
    echo "  sudo bash /usr/local/share/kube-vm-installer/install.sh --uninstall" >&2
    exit 1
fi
exit 0
