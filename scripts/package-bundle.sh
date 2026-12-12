#!/usr/bin/env bash
# Assemble the linux/amd64 kube-vm installer bundle from build outputs.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/package-bundle.sh [options]
  --version VERSION     Bundle version recorded in VERSION (required)
  --kube-vm-bin DIR     Directory containing kube-vm, kubevmctl, kube-vm-builder (required)
  --systemd DIR         Directory containing kube-vm systemd units (required)
  --init-assets DIR     kube-vm-init output directory with linux-*-amd64 and initramfs*.cpio.gz (required)
  --install-script FILE install.sh to embed (default: <repo>/install.sh)
  --manifest FILE       Optional source manifest (e.g. commit SHAs) to embed as SOURCES
  --out DIR             Output directory (default: ./dist)

Produces DIR/kube-vm-installer-linux-amd64.tar.gz and a matching .sha256 file.
EOF
}

die() { echo "package-bundle: $*" >&2; exit 1; }

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
version='' bin_dir='' systemd_dir='' init_dir='' manifest=''
install_script="$repo/install.sh"
out_dir="$PWD/dist"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) version=${2:?}; shift 2 ;;
        --kube-vm-bin) bin_dir=${2:?}; shift 2 ;;
        --systemd) systemd_dir=${2:?}; shift 2 ;;
        --init-assets) init_dir=${2:?}; shift 2 ;;
        --install-script) install_script=${2:?}; shift 2 ;;
        --manifest) manifest=${2:?}; shift 2 ;;
        --out) out_dir=${2:?}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
done

[[ -n "$version" ]] || die "--version is required"
[[ "$version" =~ ^[A-Za-z0-9._+-]+$ ]] || die "invalid version: $version"
for d in "$bin_dir" "$systemd_dir" "$init_dir"; do
    [[ -n "$d" && -d "$d" ]] || die "missing or invalid input directory: '${d}'"
done
[[ -f "$install_script" ]] || die "install script not found: $install_script"

name=kube-vm-installer-linux-amd64
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
root="$stage/$name"
mkdir -p "$root/bin" "$root/systemd" "$root/kernels" "$root/ramdisks"

for b in kube-vm kubevmctl kube-vm-builder; do
    [[ -f "$bin_dir/$b" ]] || die "missing binary: $bin_dir/$b"
    install -m 0755 "$bin_dir/$b" "$root/bin/$b"
done

for u in kube-vm.service kube-vm-builder.service kube-vm.target; do
    [[ -f "$systemd_dir/$u" ]] || die "missing systemd unit: $systemd_dir/$u"
    install -m 0644 "$systemd_dir/$u" "$root/systemd/$u"
done

shopt -s nullglob
kernels=("$init_dir"/linux-*-amd64)
ramdisks=("$init_dir"/initramfs*.cpio.gz)
shopt -u nullglob
[[ ${#kernels[@]} -gt 0 ]] || die "no linux-*-amd64 kernel found in $init_dir"
[[ ${#ramdisks[@]} -gt 0 ]] || die "no initramfs*.cpio.gz found in $init_dir"
for k in "${kernels[@]}"; do install -m 0644 "$k" "$root/kernels/"; done
for r in "${ramdisks[@]}"; do install -m 0644 "$r" "$root/ramdisks/"; done

install -m 0755 "$install_script" "$root/install.sh"
printf '%s\n' "$version" > "$root/VERSION"
if [[ -n "$manifest" ]]; then
    [[ -f "$manifest" ]] || die "manifest not found: $manifest"
    install -m 0644 "$manifest" "$root/SOURCES"
fi

(cd "$root" && find . -type f -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > "$stage/SHA256SUMS")
mv -- "$stage/SHA256SUMS" "$root/SHA256SUMS"

mkdir -p "$out_dir"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out_dir/$name.tar.gz" "$name"
(cd "$out_dir" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")
echo "Created $out_dir/$name.tar.gz"
