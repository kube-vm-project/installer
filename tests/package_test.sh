#!/usr/bin/env bash
# Builds .deb and .rpm packages from fake bundles and checks their contents.
# Requires nfpm (skipped when missing unless KUBE_VM_REQUIRE_NFPM=1). With
# KUBE_VM_PACKAGE_E2E=1 and Docker, install, upgrade and remove the packages in
# Debian and Fedora containers.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=tests/lib.sh
source "$repo/tests/lib.sh"
nfpm=${NFPM:-nfpm}

if ! command -v "$nfpm" >/dev/null 2>&1; then
    [[ "${KUBE_VM_REQUIRE_NFPM:-0}" != 1 ]] || fail "nfpm not found"
    echo "SKIP: nfpm not found"; exit 0
fi
if [[ "$(uname -m)" != x86_64 ]]; then
    echo "SKIP: package tests require x86_64"; exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

for v in v0.1.0:7.3.6 v0.2.0:7.4.0 dev-abc1234-7:7.4.0; do
    make_bundle "${v%%:*}" "$tmp/${v%%:*}" "$tmp/src" "${v##*:}"
    bash "$repo/scripts/package-native.sh" --nfpm "$nfpm" --out "$tmp/pkgs/${v%%:*}" \
        --bundle "$tmp/${v%%:*}/kube-vm-installer-linux-amd64.tar.gz" >/dev/null
done
deb="$tmp/pkgs/v0.1.0/kube-vm-linux-amd64.deb"
rpm="$tmp/pkgs/v0.1.0/kube-vm-linux-amd64.rpm"
[[ -f "$deb" && -f "$deb.sha256" && -f "$rpm" && -f "$rpm.sha256" ]] || fail "packages not produced"
pass "package-native.sh produces deb and rpm"

if command -v dpkg-deb >/dev/null 2>&1; then
    [[ "$(dpkg-deb -f "$deb" Version)" == 0.1.0-1 ]] || fail "unexpected deb version $(dpkg-deb -f "$deb" Version)"
    dev_version=$(dpkg-deb -f "$tmp/pkgs/dev-abc1234-7/kube-vm-linux-amd64.deb" Version)
    [[ "$dev_version" == 0.0.0~dev.abc1234.7-1 ]] || fail "unexpected dev deb version $dev_version"
    listing=$(dpkg-deb -c "$deb")
    for f in ./usr/bin/kube-vm ./usr/bin/kubevmctl ./usr/bin/kube-vm-builder ./usr/bin/kube-vm-switchd \
        ./usr/bin/kube-vm-switchctl ./usr/lib/kube-vm-switch/switch.bpf.o \
        ./usr/lib/systemd/system/kube-vm-switch.service ./var/lib/kube-vm/kernels/linux-7.3.6-amd64 \
        ./var/lib/kube-vm/kernels/linux-shirudo-amd64 ./var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz; do
        grep -q " $f\$" <<< "$listing" || fail "$f missing from deb"
    done
    if grep -q -e kube-vm-installer -e '/usr/local' <<< "$listing"; then
        fail "deb contains script-installer files"
    fi
    grep -q '^drwx------ .* ./var/lib/kube-vm/kernels/$' <<< "$listing" || fail "deb kernels dir not private"
    dpkg-deb -x "$deb" "$tmp/x"
    grep -q 'ExecStart=/usr/bin/kube-vm-switchd --bpf-object /usr/lib/kube-vm-switch/switch.bpf.o ' \
        "$tmp/x/usr/lib/systemd/system/kube-vm-switch.service" || fail "deb switch unit not rewritten"
    grep -q 'ExecStart=/usr/bin/kube-vm ' "$tmp/x/usr/lib/systemd/system/kube-vm.service" \
        || fail "deb kube-vm unit not rewritten"
    pass "deb metadata and contents"
fi

if [[ "${KUBE_VM_PACKAGE_E2E:-0}" != 1 ]]; then
    echo "SKIP: set KUBE_VM_PACKAGE_E2E=1 to install packages in containers"; exit 0
fi
command -v docker >/dev/null 2>&1 || fail "docker is required for KUBE_VM_PACKAGE_E2E=1"
cp "$repo/install.sh" "$tmp/pkgs/install.sh"

# Common checks run inside both containers; $1/$2/$3 are install, upgrade and remove commands.
# shellcheck disable=SC2016
checks='
set -eu
install_cmd=$1 upgrade_cmd=$2 remove_cmd=$3
$install_cmd /pkgs/v0.1.0/kube-vm-linux-amd64.$EXT
test -x /usr/bin/kube-vm-switchd
test -f /usr/lib/kube-vm-switch/switch.bpf.o
test -f /var/lib/kube-vm/kernels/linux-7.3.6-amd64
test -s /var/lib/kube-vm/kernels/linux-shirudo-amd64
test -s /var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz
test -f /etc/kube-vm/config.json
if bash /pkgs/install.sh --uninstall 2>/dev/null; then echo "install.sh ignored package"; exit 1; fi
$upgrade_cmd /pkgs/v0.2.0/kube-vm-linux-amd64.$EXT
grep -q v0.2.0 /usr/bin/kubevmctl
test -f /var/lib/kube-vm/kernels/linux-7.4.0-amd64
grep -q v0.2.0 /var/lib/kube-vm/kernels/linux-shirudo-amd64
grep -q v0.2.0 /var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz
test ! -e /var/lib/kube-vm/kernels/linux-7.3.6-amd64
$remove_cmd kube-vm
test ! -e /var/lib/kube-vm/kernels/linux-shirudo-amd64
test ! -e /var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz
test ! -e /usr/bin/kube-vm
test -f /etc/kube-vm/config.json
'

docker run --rm -e EXT=deb -v "$tmp/pkgs:/pkgs:ro" debian:bookworm bash -c "$checks
apt-get purge -y -qq kube-vm >/dev/null
test ! -e /etc/kube-vm && test ! -e /var/lib/kube-vm
" _ 'apt-get install -y -qq' 'apt-get install -y -qq' 'apt-get remove -y -qq' >/dev/null \
    || fail "deb install/upgrade/remove/purge in Debian"
pass "deb install, upgrade, remove and purge"

docker run --rm -e EXT=rpm -v "$tmp/pkgs:/pkgs:ro" fedora:latest bash -c "$checks" _ \
    'dnf install -y -q' 'dnf upgrade -y -q' 'dnf remove -y -q' >/dev/null \
    || fail "rpm install/upgrade/remove in Fedora"
pass "rpm install, upgrade and remove"
