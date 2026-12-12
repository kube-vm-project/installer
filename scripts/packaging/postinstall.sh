#!/bin/sh
# kube-vm package post-install script.
#   deb: configure <previous-version>   (empty previous version on first install)
#   rpm: 1 (first install) | 2+ (upgrade)
# Set KUBE_VM_NO_START=1 to leave services untouched.
set -e

upgrade=0
case "$1" in
    configure) [ -n "$2" ] && upgrade=1 ;;
    1) ;;
    [0-9]*) upgrade=1 ;;
    *) exit 0 ;;
esac

if [ ! -e /etc/kube-vm/config.json ]; then
    /usr/bin/kube-vm config init \
        || echo "warning: 'kube-vm config init' failed; run it manually" >&2
fi

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl daemon-reload || true
    if [ "${KUBE_VM_NO_START:-0}" != 1 ]; then
        if [ "$upgrade" = 1 ]; then
            # Keep the administrator's choices; restart only running services.
            systemctl try-restart kube-vm.service kube-vm-builder.service kube-vm-switch.service || true
        else
            systemctl enable kube-vm.service kube-vm-builder.service kube-vm.target || true
            systemctl start kube-vm.target \
                || echo "warning: kube-vm.target failed to start; see 'journalctl -u kube-vm'" >&2
        fi
    fi
fi

if [ "$upgrade" = 0 ] && [ ! -e /etc/kube-vm-switch.conf ]; then
    echo "To use kube-vm-switch, write UPLINK=<interface> to /etc/kube-vm-switch.conf," \
        "then run: systemctl enable --now kube-vm-switch.service"
fi
exit 0
