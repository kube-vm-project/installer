#!/usr/bin/env bash
# Shared helpers for the installer tests.

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# make_bundle VERSION OUT_DIR WORK_DIR [KERNEL_VERSION]
# Builds a bundle from fake kube-vm, kube-vm-builder, kube-vm-switch and
# kube-vm-init outputs. The fake kube-vm writes /etc/kube-vm/config.json on
# 'config init' so package scripts can be exercised.
make_bundle() {
    local version=$1 out=$2 w=$3 kernel=${4:-7.3.6} repo b r
    repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
    rm -rf -- "$w"
    mkdir -p "$w/kube-vm/bin" "$w/kube-vm/systemd" "$w/builder/bin" "$w/builder/systemd" \
        "$w/switch/bin" "$w/switch/systemd" "$w/switch/lib/kube-vm-switch" "$w/init"
    cat > "$w/kube-vm/bin/kube-vm" <<EOF
#!/bin/sh
if [ "\$1 \$2" = "config init" ]; then
    mkdir -p /etc/kube-vm && echo '{}' > /etc/kube-vm/config.json
fi
echo "kube-vm $version"
EOF
    for b in kube-vm/bin/kubevmctl builder/bin/kube-vm-builder switch/bin/kube-vm-switchd \
        switch/bin/kube-vm-switchctl; do
        printf '#!/bin/sh\necho %s %s\n' "${b##*/}" "$version" > "$w/$b"
    done
    printf '[Service]\nExecStart=/usr/local/bin/kube-vm --config /etc/kube-vm/config.json\n' \
        > "$w/kube-vm/systemd/kube-vm.service"
    printf '[Service]\nExecStart=/usr/local/bin/kube-vm-builder serve --config /etc/kube-vm/config.json\n' \
        > "$w/builder/systemd/kube-vm-builder.service"
    printf '[Unit]\nDescription=kube-vm\n' > "$w/kube-vm/systemd/kube-vm.target"
    # shellcheck disable=SC2016
    printf '[Service]\nEnvironmentFile=/etc/kube-vm-switch.conf\nExecStart=/usr/local/bin/kube-vm-switchd --uplink ${UPLINK} --manage-promisc\n' \
        > "$w/switch/systemd/kube-vm-switch.service"
    echo bpf > "$w/switch/lib/kube-vm-switch/switch.bpf.o"
    echo "kernel $kernel" > "$w/init/linux-$kernel-amd64"
    for r in initramfs.cpio.gz initramfs-init.cpio.gz initramfs-busybox.cpio.gz \
        linux-shirudo-amd64 initramfs-shirudo.cpio.gz shirudo-runtime.tar.gz; do
        echo "$r $version" > "$w/init/$r"
    done
    echo "kube-vm abc123" > "$w/SOURCES"
    bash "$repo/scripts/package-bundle.sh" --version "$version" --component "$w/kube-vm" \
        --component "$w/builder" --component "$w/switch" --init-assets "$w/init" \
        --manifest "$w/SOURCES" --out "$out" >/dev/null
}
