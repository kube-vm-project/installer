#!/usr/bin/env bash
# Packages a fake bundle and verifies a staged installation with install.sh.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

mkdir -p "$tmp/bin" "$tmp/systemd" "$tmp/init"
for b in kube-vm kubevmctl kube-vm-builder; do
    printf '#!/bin/sh\necho %s\n' "$b" > "$tmp/bin/$b"
done
for u in kube-vm.service kube-vm-builder.service; do
    printf '[Service]\nExecStart=/usr/local/bin/%s --config /etc/kube-vm/config.json\n' "${u%.service}" > "$tmp/systemd/$u"
done
printf '[Unit]\nDescription=kube-vm\n' > "$tmp/systemd/kube-vm.target"
echo kernel > "$tmp/init/linux-7.3.6-amd64"
for r in initramfs.cpio.gz initramfs-init.cpio.gz initramfs-busybox.cpio.gz; do
    echo "$r" > "$tmp/init/$r"
done
echo "kube-vm abc123" > "$tmp/SOURCES"

bash "$repo/scripts/package-bundle.sh" --version v0.0.0-test --kube-vm-bin "$tmp/bin" \
    --systemd "$tmp/systemd" --init-assets "$tmp/init" --manifest "$tmp/SOURCES" --out "$tmp/dist" >/dev/null
bundle="$tmp/dist/kube-vm-installer-linux-amd64.tar.gz"
[[ -f "$bundle" && -f "$bundle.sha256" ]] || fail "bundle not produced"
tar -tzf "$bundle" | grep -qx 'kube-vm-installer-linux-amd64/install.sh' || fail "install.sh not embedded"
pass "package-bundle.sh produces bundle"

if [[ "$(uname -m)" != x86_64 ]]; then
    echo "SKIP: install tests require x86_64"; exit 0
fi

# Default staged install.
root="$tmp/root"
bash "$repo/install.sh" --bundle "$bundle" --root "$root" >/dev/null
for b in kube-vm kubevmctl kube-vm-builder; do
    [[ -x "$root/usr/local/bin/$b" ]] || fail "binary $b not installed"
done
[[ -f "$root/var/lib/kube-vm/kernels/linux-7.3.6-amd64" ]] || fail "kernel not installed"
[[ -f "$root/var/lib/kube-vm/ramdisks/initramfs-busybox.cpio.gz" ]] || fail "ramdisk not installed"
[[ "$(stat -c %a "$root/var/lib/kube-vm/kernels")" == 700 ]] || fail "kernels dir not private"
grep -q 'ExecStart=/usr/local/bin/kube-vm ' "$root/etc/systemd/system/kube-vm.service" || fail "unit changed unexpectedly"
pass "staged install with defaults"

# Custom prefix rewrites systemd ExecStart paths; guest assets can be skipped.
root2="$tmp/root2"
bash "$repo/install.sh" --bundle "$bundle" --root "$root2" --prefix /opt/kube-vm --no-guest-assets >/dev/null
[[ -x "$root2/opt/kube-vm/bin/kube-vm" ]] || fail "custom prefix not honoured"
grep -q 'ExecStart=/opt/kube-vm/bin/kube-vm-builder ' "$root2/etc/systemd/system/kube-vm-builder.service" \
    || fail "unit ExecStart not rewritten"
[[ ! -e "$root2/var/lib/kube-vm/kernels" ]] || fail "--no-guest-assets ignored"
pass "custom prefix and --no-guest-assets"

# Reinstall over an existing installation succeeds (upgrade path).
bash "$repo/install.sh" --bundle "$bundle" --root "$root" >/dev/null || fail "reinstall failed"
pass "reinstall"

# Tampered bundle is rejected.
echo "0000000000000000000000000000000000000000000000000000000000000000  kube-vm-installer-linux-amd64.tar.gz" \
    > "$bundle.sha256"
if bash "$repo/install.sh" --bundle "$bundle" --root "$tmp/root3" >/dev/null 2>&1; then
    fail "checksum mismatch not detected"
fi
pass "checksum mismatch rejected"

# Invalid options are rejected.
if bash "$repo/install.sh" --prefix relative/path --root "$tmp/root4" >/dev/null 2>&1; then
    fail "relative prefix accepted"
fi
pass "relative prefix rejected"
