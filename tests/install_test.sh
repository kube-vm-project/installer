#!/usr/bin/env bash
# Packages fake bundles and verifies staged installs, upgrades and uninstalls.
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=tests/lib.sh
source "$repo/tests/lib.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

make_bundle v0.1.0 "$tmp/v1" "$tmp/src1" 7.3.6
make_bundle v0.2.0 "$tmp/v2" "$tmp/src2" 7.4.0
bundle1="$tmp/v1/kube-vm-installer-linux-amd64.tar.gz"
bundle2="$tmp/v2/kube-vm-installer-linux-amd64.tar.gz"
[[ -f "$bundle1" && -f "$bundle1.sha256" ]] || fail "bundle not produced"
contents=$(tar -tzf "$bundle1")
if grep -q 'shirudo-runtime.tar.gz' <<< "$contents"; then
    fail "separate Shirudo runtime included in bundle"
fi
for f in install.sh bin/kube-vm-builder bin/kube-vm-switchd bin/kube-vm-switchctl \
    lib/kube-vm-switch/switch.bpf.o systemd/kube-vm-switch.service; do
    grep -qx "kube-vm-installer-linux-amd64/$f" <<< "$contents" || fail "$f not in bundle"
done
pass "package-bundle.sh produces bundle with kube-vm, builder and switch"

rm "$tmp/src1/switch/bin/kube-vm-switchctl"
if bash "$repo/scripts/package-bundle.sh" --version v0 --component "$tmp/src1/kube-vm" \
    --component "$tmp/src1/builder" --component "$tmp/src1/switch" --init-assets "$tmp/src1/init" \
    --out "$tmp/bad" >/dev/null 2>&1; then
    fail "bundle without kube-vm-switchctl accepted"
fi
pass "package-bundle.sh rejects missing component files"

if [[ "$(uname -m)" != x86_64 ]]; then
    echo "SKIP: install tests require x86_64"; exit 0
fi

inst() { bash "$repo/install.sh" "$@" >/dev/null; }
receipt_version() { sed -n 's/^VERSION=//p' "$1/var/lib/kube-vm-installer/receipt"; }

# Default staged install.
root="$tmp/root"
inst --bundle "$bundle1" --root "$root"
for b in kube-vm kubevmctl kube-vm-builder kube-vm-switchd kube-vm-switchctl; do
    [[ -x "$root/usr/local/bin/$b" ]] || fail "binary $b not installed"
done
[[ -f "$root/usr/local/lib/kube-vm-switch/switch.bpf.o" ]] || fail "switch BPF object not installed"
[[ -x "$root/usr/local/share/kube-vm-installer/install.sh" ]] || fail "installer copy not installed"
[[ -f "$root/var/lib/kube-vm/kernels/linux-7.3.6-amd64" ]] || fail "kernel not installed"
[[ -f "$root/var/lib/kube-vm/ramdisks/initramfs-busybox.cpio.gz" ]] || fail "ramdisk not installed"
[[ -s "$root/var/lib/kube-vm/kernels/linux-shirudo-amd64" ]] || fail "Shirudo kernel not installed"
[[ -s "$root/var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz" ]] || fail "Shirudo ramdisk not installed"
[[ "$(stat -c %a "$root/var/lib/kube-vm/kernels")" == 700 ]] || fail "kernels dir not private"
grep -q 'ExecStart=/usr/local/bin/kube-vm ' "$root/etc/systemd/system/kube-vm.service" || fail "unit changed unexpectedly"
# shellcheck disable=SC2016 # ${UPLINK} is expanded by systemd, not the shell
grep -qx 'ExecStart=/usr/local/bin/kube-vm-switchd --uplink ${UPLINK} --manage-promisc' \
    "$root/etc/systemd/system/kube-vm-switch.service" || fail "switch unit changed unexpectedly"
[[ "$(receipt_version "$root")" == v0.1.0 ]] || fail "receipt not written"
pass "staged install with defaults"

# Custom prefix rewrites unit paths (including the switch BPF object); guest assets can be skipped.
root2="$tmp/root2"
inst --bundle "$bundle1" --root "$root2" --prefix /opt/kube-vm --no-guest-assets
[[ -x "$root2/opt/kube-vm/bin/kube-vm" ]] || fail "custom prefix not honoured"
grep -q 'ExecStart=/opt/kube-vm/bin/kube-vm-builder ' "$root2/etc/systemd/system/kube-vm-builder.service" \
    || fail "unit ExecStart not rewritten"
grep -q 'ExecStart=/opt/kube-vm/bin/kube-vm-switchd --bpf-object /opt/kube-vm/lib/kube-vm-switch/switch.bpf.o --uplink' \
    "$root2/etc/systemd/system/kube-vm-switch.service" || fail "switch unit not rewritten"
[[ ! -e "$root2/var/lib/kube-vm/kernels" ]] || fail "--no-guest-assets ignored"
[[ ! -e "$root2/var/lib/kube-vm/ramdisks" ]] || fail "--no-guest-assets installed ramdisks"
pass "custom prefix and --no-guest-assets"

# --upgrade keeps the recorded prefix and guest asset choice.
inst --bundle "$bundle2" --root "$root2" --upgrade
grep -q 'v0.2.0' "$root2/opt/kube-vm/bin/kubevmctl" || fail "upgrade did not reuse prefix"
[[ ! -e "$root2/usr/local/bin/kube-vm" ]] || fail "upgrade ignored recorded prefix"
[[ ! -e "$root2/var/lib/kube-vm/kernels" ]] || fail "upgrade ignored --no-guest-assets"
pass "upgrade reuses recorded settings"

# Upgrade replaces files and removes ones the new release no longer ships.
inst --bundle "$bundle2" --root "$root" --upgrade
grep -q 'v0.2.0' "$root/usr/local/bin/kube-vm-switchd" || fail "binaries not upgraded"
[[ -f "$root/var/lib/kube-vm/kernels/linux-7.4.0-amd64" ]] || fail "new kernel not installed"
grep -q v0.2.0 "$root/var/lib/kube-vm/kernels/linux-shirudo-amd64" || fail "Shirudo kernel not upgraded"
grep -q v0.2.0 "$root/var/lib/kube-vm/ramdisks/initramfs-shirudo.cpio.gz" || fail "Shirudo ramdisk not upgraded"
[[ ! -e "$root/var/lib/kube-vm/kernels/linux-7.3.6-amd64" ]] || fail "obsolete kernel not removed"
[[ "$(receipt_version "$root")" == v0.2.0 ]] || fail "receipt not updated"
pass "upgrade"

out=$(bash "$repo/install.sh" --bundle "$bundle2" --root "$root" --upgrade)
grep -q 'up to date' <<< "$out" || fail "same-version upgrade not skipped"
if bash "$repo/install.sh" --bundle "$bundle1" --root "$root" --upgrade >/dev/null 2>&1; then
    fail "downgrade accepted without --force"
fi
inst --bundle "$bundle1" --root "$root" --upgrade --force
[[ "$(receipt_version "$root")" == v0.1.0 ]] || fail "forced downgrade failed"
if bash "$repo/install.sh" --bundle "$bundle1" --root "$tmp/empty" --upgrade >/dev/null 2>&1; then
    fail "--upgrade without an installation accepted"
fi
pass "upgrade skips current version, refuses downgrades and requires an installation"

# Reinstall over an existing installation succeeds.
inst --bundle "$bundle1" --root "$root" || fail "reinstall failed"
pass "reinstall"

# Uninstall removes installed files but keeps configuration and data.
mkdir -p "$root/etc/kube-vm" "$root/var/lib/kube-vm/vms"
echo '{}' > "$root/etc/kube-vm/config.json"
echo disk > "$root/var/lib/kube-vm/vms/disk.img"
inst --root "$root" --uninstall
for f in usr/local/bin/kube-vm usr/local/bin/kube-vm-switchd usr/local/lib/kube-vm-switch \
    usr/local/share/kube-vm-installer etc/systemd/system/kube-vm-switch.service \
    var/lib/kube-vm/kernels var/lib/kube-vm/ramdisks var/lib/kube-vm-installer; do
    [[ ! -e "$root/$f" ]] || fail "$f not removed by --uninstall"
done
[[ -f "$root/etc/kube-vm/config.json" && -f "$root/var/lib/kube-vm/vms/disk.img" ]] \
    || fail "--uninstall removed configuration or data"
inst --root "$root" --uninstall || fail "repeated uninstall failed"
pass "uninstall keeps configuration and data"

# Uninstall of an installation made before receipts existed, then purge.
inst --bundle "$bundle1" --root "$root"
rm "$root/var/lib/kube-vm-installer/receipt"
inst --root "$root" --uninstall --purge
[[ ! -e "$root/usr/local/bin/kube-vm" ]] || fail "legacy uninstall left binaries"
[[ ! -e "$root/etc/kube-vm" && ! -e "$root/var/lib/kube-vm" ]] || fail "--purge left configuration or data"
pass "legacy uninstall and purge"

# Tampered bundle is rejected.
echo "0000000000000000000000000000000000000000000000000000000000000000  kube-vm-installer-linux-amd64.tar.gz" \
    > "$bundle1.sha256"
if bash "$repo/install.sh" --bundle "$bundle1" --root "$tmp/root3" >/dev/null 2>&1; then
    fail "checksum mismatch not detected"
fi
pass "checksum mismatch rejected"

# Invalid options are rejected.
if bash "$repo/install.sh" --prefix relative/path --root "$tmp/root4" >/dev/null 2>&1; then
    fail "relative prefix accepted"
fi
if bash "$repo/install.sh" --purge --root "$tmp/root4" >/dev/null 2>&1; then
    fail "--purge without --uninstall accepted"
fi
pass "invalid options rejected"
