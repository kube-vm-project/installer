#!/bin/sh
# kube-vm package pre-removal script (deb: remove|upgrade|..., rpm: 0 removal | 1 upgrade).
set -e

case "$1" in
    remove|0)
        if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
            systemctl disable --now kube-vm.target kube-vm.service kube-vm-builder.service \
                kube-vm-switch.service >/dev/null 2>&1 || true
        fi
        ;;
esac
exit 0
