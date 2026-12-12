#!/bin/sh
# kube-vm package post-removal script (deb: remove|purge|upgrade|..., rpm: 0 removal | 1 upgrade).
set -e

case "$1" in
    remove|purge|0)
        if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
            systemctl daemon-reload || true
            systemctl reset-failed kube-vm.service kube-vm-builder.service \
                kube-vm-switch.service >/dev/null 2>&1 || true
        fi
        ;;
esac

# Only an explicit 'apt purge' deletes configuration and data (including VM disks).
if [ "$1" = purge ]; then
    rm -rf /etc/kube-vm /etc/kube-vm-switch.conf /var/lib/kube-vm
fi
exit 0
