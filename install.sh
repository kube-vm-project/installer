#!/usr/bin/env bash
# Install kube-vm and kube-vm-init assets on a Linux x86_64 server.
#
#   curl -fsSL https://raw.githubusercontent.com/kube-vm-project/installer/main/install.sh | sudo bash
#
# Run with --help for options.
set -euo pipefail

REPO=${KUBE_VM_INSTALLER_REPO:-kube-vm-project/installer}
VERSION=latest
BUNDLE=''
PREFIX=/usr/local
DATA_DIR=/var/lib/kube-vm
CONFIG=/etc/kube-vm/config.json
ROOT=''
DO_CONFIG=1
DO_START=1
DO_GUEST=1
ASSET=kube-vm-installer-linux-amd64.tar.gz
DEFAULT_BINDIR=/usr/local/bin

usage() {
    cat <<EOF
Usage: install.sh [options]

Installs kube-vm, kubevmctl and kube-vm-builder, the kube-vm-init kernel and
initramfs images, and the kube-vm systemd units on a Linux x86_64 server.

Options:
  --version TAG     Release of $REPO to install (default: latest)
  --bundle FILE     Install from a local $ASSET instead of downloading
                    (FILE.sha256 is verified when present)
  --repo OWNER/REPO Repository to download releases from (default: $REPO)
  --prefix DIR      Installation prefix for binaries (default: $PREFIX)
  --data-dir DIR    kube-vm data directory for kernels/ramdisks (default: $DATA_DIR)
  --no-config       Do not run 'kube-vm config init' when no configuration exists
  --no-start        Install systemd units but do not enable or (re)start services
  --no-guest-assets Do not install the kube-vm-init kernel and initramfs images
  --root DIR        Stage the installation beneath DIR (packaging/testing); implies
                    --no-config and --no-start and does not require root
  -h, --help        Show this help
EOF
}

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

abs_path() {
    [[ "$1" == /* ]] || die "$2 must be an absolute path: $1"
    [[ "$1" != *..* ]] || die "$2 must not contain '..': $1"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version) VERSION=${2:?--version requires a value}; shift 2 ;;
            --bundle) BUNDLE=${2:?--bundle requires a value}; shift 2 ;;
            --repo) REPO=${2:?--repo requires a value}; shift 2 ;;
            --prefix) PREFIX=${2:?--prefix requires a value}; shift 2 ;;
            --data-dir) DATA_DIR=${2:?--data-dir requires a value}; shift 2 ;;
            --no-config) DO_CONFIG=0; shift ;;
            --no-start) DO_START=0; shift ;;
            --no-guest-assets) DO_GUEST=0; shift ;;
            --root) ROOT=${2:?--root requires a value}; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "unknown option: $1" ;;
        esac
    done
    abs_path "$PREFIX" --prefix
    abs_path "$DATA_DIR" --data-dir
    PREFIX=${PREFIX%/}; DATA_DIR=${DATA_DIR%/}
    [[ -n "$PREFIX" && -n "$DATA_DIR" ]] || die "--prefix and --data-dir must not be /"
    [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "invalid --repo: $REPO"
    [[ "$VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] || die "invalid --version: $VERSION"
    if [[ -n "$ROOT" ]]; then
        abs_path "$ROOT" --root
        ROOT=${ROOT%/}
        DO_CONFIG=0
        DO_START=0
    fi
}

preflight() {
    [[ "$(uname -s)" == Linux ]] || die "kube-vm requires Linux"
    case "$(uname -m)" in
        x86_64|amd64) ;;
        *) die "kube-vm requires an x86_64 (amd64) server; found $(uname -m)" ;;
    esac
    if [[ -z "$ROOT" && "$(id -u)" -ne 0 ]]; then
        die "run as root (for example: sudo bash install.sh), or use --root to stage"
    fi
    local cmd
    for cmd in tar sha256sum install mktemp; do
        command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
    done
    if [[ -z "$BUNDLE" ]]; then
        command -v curl >/dev/null 2>&1 || die "curl is required to download releases (or use --bundle)"
    fi
    if [[ -z "$ROOT" ]]; then
        [[ -c /dev/kvm ]] || warn "/dev/kvm not found: enable virtualisation (VT-x/AMD-V) and load the kvm module before running VMs"
        command -v docker >/dev/null 2>&1 || warn "docker not found: kube-vm-builder needs Docker Engine to build images"
    fi
}

fetch_bundle() {
    local dest=$1 base
    if [[ -n "$BUNDLE" ]]; then
        [[ -f "$BUNDLE" ]] || die "bundle not found: $BUNDLE"
        cp -- "$BUNDLE" "$dest/$ASSET"
        if [[ -f "$BUNDLE.sha256" ]]; then
            cp -- "$BUNDLE.sha256" "$dest/$ASSET.sha256"
        else
            warn "no $BUNDLE.sha256 found; skipping outer checksum verification"
            return
        fi
    else
        if [[ "$VERSION" == latest ]]; then
            base="https://github.com/$REPO/releases/latest/download"
        else
            base="https://github.com/$REPO/releases/download/$VERSION"
        fi
        log "Downloading $ASSET ($VERSION) from $REPO"
        curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$dest/$ASSET" "$base/$ASSET" \
            || die "download failed: $base/$ASSET"
        curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$dest/$ASSET.sha256" "$base/$ASSET.sha256" \
            || die "download failed: $base/$ASSET.sha256"
    fi
    (cd "$dest" && sha256sum --check --quiet "$ASSET.sha256") || die "bundle checksum mismatch"
}

# Atomically replace a file so running binaries are not overwritten in place.
install_file() {
    local mode=$1 src=$2 dst=$3 tmp
    [[ -d "$(dirname -- "$dst")" ]] || install -d -m 0755 "$(dirname -- "$dst")"
    tmp=$(mktemp "$(dirname -- "$dst")/.$(basename -- "$dst").XXXXXX")
    install -m "$mode" "$src" "$tmp"
    mv -f -- "$tmp" "$dst"
}

main() {
    parse_args "$@"
    preflight

    local work
    work=$(mktemp -d)
    # shellcheck disable=SC2064
    trap "rm -rf -- '$work'" EXIT

    fetch_bundle "$work"
    tar -xzf "$work/$ASSET" -C "$work" --no-same-owner
    local src="$work/kube-vm-installer-linux-amd64"
    [[ -f "$src/SHA256SUMS" ]] || die "bundle is missing SHA256SUMS"
    (cd "$src" && sha256sum --check --quiet SHA256SUMS) || die "bundle contents failed checksum verification"
    log "Installing kube-vm bundle $(cat "$src/VERSION" 2>/dev/null || echo unknown)"

    local bindir="$PREFIX/bin" b u
    for b in kube-vm kubevmctl kube-vm-builder; do
        install_file 0755 "$src/bin/$b" "$ROOT$bindir/$b"
    done
    log "Installed binaries to $ROOT$bindir"

    local unitdir="$ROOT/etc/systemd/system"
    for u in kube-vm.service kube-vm-builder.service kube-vm.target; do
        install_file 0644 "$src/systemd/$u" "$unitdir/$u"
        if [[ "$bindir" != "$DEFAULT_BINDIR" ]]; then
            sed -i "s|$DEFAULT_BINDIR/|$bindir/|g" "$unitdir/$u"
        fi
    done
    log "Installed systemd units to $unitdir"

    if [[ "$DO_CONFIG" == 1 ]]; then
        if [[ -e "$CONFIG" ]]; then
            log "Keeping existing configuration $CONFIG"
        else
            log "Initialising configuration with 'kube-vm config init'"
            if [[ "$DATA_DIR" == /var/lib/kube-vm ]]; then
                "$bindir/kube-vm" config init
            else
                "$bindir/kube-vm" config init --data-dir "$DATA_DIR"
            fi
        fi
    fi

    if [[ "$DO_GUEST" == 1 ]]; then
        local f
        for f in "$ROOT$DATA_DIR" "$ROOT$DATA_DIR/kernels" "$ROOT$DATA_DIR/ramdisks"; do
            [[ -d "$f" ]] || install -d -m 0700 "$f"
        done
        for f in "$src"/kernels/* "$src"/ramdisks/*; do
            if [[ -f "$f" ]]; then
                install_file 0644 "$f" "$ROOT$DATA_DIR/$(basename -- "$(dirname -- "$f")")/$(basename -- "$f")"
            fi
        done
        log "Installed kube-vm-init kernel and initramfs images to $ROOT$DATA_DIR"
    fi

    if [[ -z "$ROOT" ]]; then
        if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
            systemctl daemon-reload
            if [[ "$DO_START" == 1 ]]; then
                systemctl enable kube-vm.service kube-vm-builder.service kube-vm.target
                systemctl restart kube-vm.target
                log "Started kube-vm.target"
            fi
        else
            warn "systemd not detected; start kube-vm and kube-vm-builder manually"
        fi
    fi

    log "Done. Web UI: https://127.0.0.1:9090 (token and TLS paths are in $CONFIG)"
}

main "$@"
