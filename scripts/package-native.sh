#!/usr/bin/env bash
# Build kube-vm .deb and .rpm packages from an installer bundle using nfpm.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/package-native.sh [options]
  --bundle FILE      kube-vm-installer-linux-amd64.tar.gz to package (required;
                     FILE.sha256 is verified when present)
  --out DIR          Output directory (default: ./dist)
  --formats LIST     Comma-separated package formats (default: deb,rpm)
  --nfpm PATH        nfpm executable (default: nfpm from PATH)

Produces DIR/kube-vm-linux-amd64.deb and DIR/kube-vm-linux-amd64.rpm with
matching .sha256 files. Packages install binaries to /usr/bin, systemd units to
/usr/lib/systemd/system and guest assets to /var/lib/kube-vm.
EOF
}

die() { echo "package-native: $*" >&2; exit 1; }

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
bundle='' formats=deb,rpm nfpm=nfpm
out_dir="$PWD/dist"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bundle) bundle=${2:?}; shift 2 ;;
        --out) out_dir=${2:?}; shift 2 ;;
        --formats) formats=${2:?}; shift 2 ;;
        --nfpm) nfpm=${2:?}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
done

[[ -n "$bundle" && -f "$bundle" ]] || die "--bundle must name an existing bundle"
command -v "$nfpm" >/dev/null 2>&1 || die "nfpm not found (https://nfpm.goreleaser.com/install/)"
bundle=$(cd -- "$(dirname -- "$bundle")" && pwd)/$(basename -- "$bundle")

name=kube-vm-installer-linux-amd64
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

tar -xzf "$bundle" -C "$work" "$name/install.sh" "$name/VERSION"
version=$(cat "$work/$name/VERSION")

# Lay the files out exactly as install.sh would for a /usr installation.
stage="$work/root"
bash "$work/$name/install.sh" --bundle "$bundle" --root "$stage" --prefix /usr \
    --data-dir /var/lib/kube-vm --systemd-dir /usr/lib/systemd/system >/dev/null
# The script-installation receipt and installer copy are not part of packages.
rm -rf -- "$stage/var/lib/kube-vm-installer" "$stage/usr/share/kube-vm-installer"

# Map the bundle version onto a version deb and rpm both order correctly:
# v1.2.3 -> 1.2.3, v1.2.3-rc.1 -> 1.2.3~rc.1, dev-abc1234-7 -> 0.0.0~dev.abc1234.7
v=${version#v}
if [[ "$v" =~ ^([0-9]+(\.[0-9]+)*)(-(.+))?$ ]]; then
    pkg_version=${BASH_REMATCH[1]} prerelease=${BASH_REMATCH[4]}
else
    pkg_version=0.0.0 prerelease=$v
fi
prerelease=$(printf '%s' "$prerelease" | tr -c 'A-Za-z0-9.' '.')

config="$work/nfpm.yaml"
{
    cat <<EOF
name: kube-vm
arch: amd64
platform: linux
version: "$pkg_version"
version_schema: none
prerelease: "$prerelease"
release: "1"
section: admin
priority: optional
maintainer: kube-vm-project <https://github.com/kube-vm-project>
vendor: kube-vm-project
homepage: https://github.com/kube-vm-project/installer
license: Apache-2.0
description: |-
  kube-vm virtual machine manager.
  Includes kube-vm, kubevmctl, kube-vm-builder, kube-vm-switch and the
  kube-vm-init guest kernel and initramfs images.
scripts:
  preinstall: $repo/scripts/packaging/preinstall.sh
  postinstall: $repo/scripts/packaging/postinstall.sh
  preremove: $repo/scripts/packaging/preremove.sh
  postremove: $repo/scripts/packaging/postremove.sh
contents:
EOF
    for d in /usr/lib/kube-vm-switch:0755 /var/lib/kube-vm:0700 /var/lib/kube-vm/kernels:0700 \
        /var/lib/kube-vm/ramdisks:0700; do
        [[ -d "$stage${d%:*}" ]] || continue
        printf '  - dst: "%s"\n    type: dir\n    file_info:\n      mode: 0%s\n' "${d%:*}" "${d##*:0}"
    done
    while IFS= read -r f; do
        printf '  - src: "%s"\n    dst: "/%s"\n    file_info:\n      mode: 0%s\n' \
            "$stage/$f" "$f" "$(stat -c %a "$stage/$f")"
    done < <(cd "$stage" && find . -type f -printf '%P\n' | LC_ALL=C sort)
} > "$config"

mkdir -p "$out_dir"
IFS=, read -r -a format_list <<< "$formats"
for fmt in "${format_list[@]}"; do
    case "$fmt" in deb|rpm) ;; *) die "unsupported format: $fmt" ;; esac
    target="kube-vm-linux-amd64.$fmt"
    "$nfpm" package --config "$config" --packager "$fmt" --target "$out_dir/$target" >/dev/null
    (cd "$out_dir" && sha256sum "$target" > "$target.sha256")
    echo "Created $out_dir/$target ($pkg_version${prerelease:+~$prerelease})"
done
