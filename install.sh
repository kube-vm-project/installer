#!/usr/bin/env bash
# Install, upgrade or uninstall kube-vm on a Linux x86_64 server.
#
#   curl -fsSL https://github.com/kube-vm-project/installer/releases/latest/download/install.sh | sudo bash
#   curl -fsSL .../install.sh | sudo bash -s -- --upgrade
#   curl -fsSL .../install.sh | sudo bash -s -- --uninstall
#
# Run with --help for options.
set -euo pipefail

REPO=${KUBE_VM_INSTALLER_REPO:-kube-vm-project/installer}
VERSION=latest
BUNDLE=''
MODE=install
FORCE=0
PURGE=0
# Empty values are resolved from the previous installation, then defaults.
PREFIX=''
DATA_DIR=''
SYSTEMD_DIR=''
GUEST=''
ROOT=''
DO_CONFIG=1
DO_START=1
ASSET=kube-vm-installer-linux-amd64.tar.gz
DEFAULT_PREFIX=/usr/local
DEFAULT_DATA_DIR=/var/lib/kube-vm
DEFAULT_SYSTEMD_DIR=/etc/systemd/system
CONFIG_DIR=/etc/kube-vm
CONFIG=$CONFIG_DIR/config.json
SWITCH_CONF=/etc/kube-vm-switch.conf
RECEIPT_DIR=/var/lib/kube-vm-installer
RECEIPT=$RECEIPT_DIR/receipt
PACKAGE_NAME=kube-vm
BINARIES=(kube-vm kubevmctl kube-vm-builder kube-vm-switchd kube-vm-switchctl)
UNITS=(kube-vm.service kube-vm-builder.service kube-vm.target kube-vm-switch.service)
SWITCH_BPF=lib/kube-vm-switch/switch.bpf.o

usage() {
    cat <<EOF
Usage: install.sh [options]

Installs kube-vm, kubevmctl, kube-vm-builder, kube-vm-switchd and
kube-vm-switchctl, the kube-vm-switch BPF object, the kube-vm-init kernel and
initramfs images, and the systemd units on a Linux x86_64 server. Re-running
the installer upgrades an existing installation in place.

Modes:
  (default)         Install, or reinstall/upgrade over an existing installation
  --upgrade         Upgrade an existing installation; does nothing when the
                    installed version is current and refuses to downgrade
                    unless --force is given
  --uninstall       Stop and remove kube-vm; configuration and data are kept
  --purge           With --uninstall, also delete $CONFIG_DIR, $SWITCH_CONF and
                    the data directory (including VM disks)

Options:
  --version TAG     Release of $REPO to install (default: latest)
  --bundle FILE     Install from a local $ASSET instead of downloading
                    (FILE.sha256 is verified when present)
  --repo OWNER/REPO Repository to download releases from (default: $REPO)
  --force           With --upgrade, reinstall the same version or allow a downgrade
  --prefix DIR      Installation prefix (default: previous installation, else $DEFAULT_PREFIX)
  --data-dir DIR    kube-vm data directory for kernels/ramdisks
                    (default: previous installation, else $DEFAULT_DATA_DIR)
  --systemd-dir DIR Directory for systemd units
                    (default: previous installation, else $DEFAULT_SYSTEMD_DIR)
  --no-config       Do not run 'kube-vm config init' when no configuration exists
  --no-start        Do not enable, start or restart services
  --no-guest-assets Do not install the kube-vm-init kernel and initramfs images
  --guest-assets    Install guest assets even if a previous installation skipped them
  --root DIR        Operate beneath DIR (packaging/testing); implies --no-config
                    and --no-start and does not require root
  -h, --help        Show this help
EOF
}

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

check_path() {
    [[ "$1" == /* ]] || die "$2 must be an absolute path: $1"
    [[ "$1" != *..* ]] || die "$2 must not contain '..': $1"
    [[ "$1" =~ ^[A-Za-z0-9._/+-]+$ ]] || die "$2 contains unsupported characters: $1"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version) VERSION=${2:?--version requires a value}; shift 2 ;;
            --bundle) BUNDLE=${2:?--bundle requires a value}; shift 2 ;;
            --repo) REPO=${2:?--repo requires a value}; shift 2 ;;
            --upgrade) MODE=upgrade; shift ;;
            --uninstall) MODE=uninstall; shift ;;
            --purge) PURGE=1; shift ;;
            --force) FORCE=1; shift ;;
            --prefix) PREFIX=${2:?--prefix requires a value}; shift 2 ;;
            --data-dir) DATA_DIR=${2:?--data-dir requires a value}; shift 2 ;;
            --systemd-dir) SYSTEMD_DIR=${2:?--systemd-dir requires a value}; shift 2 ;;
            --no-config) DO_CONFIG=0; shift ;;
            --no-start) DO_START=0; shift ;;
            --no-guest-assets) GUEST=0; shift ;;
            --guest-assets) GUEST=1; shift ;;
            --root) ROOT=${2:?--root requires a value}; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "unknown option: $1" ;;
        esac
    done
    [[ "$PURGE" == 0 || "$MODE" == uninstall ]] || die "--purge requires --uninstall"
    [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "invalid --repo: $REPO"
    [[ "$VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] || die "invalid --version: $VERSION"
    if [[ -n "$ROOT" ]]; then
        check_path "$ROOT" --root
        ROOT=${ROOT%/}
        DO_CONFIG=0
        DO_START=0
    fi
}

# Reads the receipt written by a previous installation. It is parsed rather
# than sourced so its contents are never executed.
load_receipt() {
    HAVE_RECEIPT=0 OLD_VERSION='' OLD_PREFIX='' OLD_DATA_DIR='' OLD_SYSTEMD_DIR='' OLD_GUEST=''
    OLD_FILES=()
    [[ -f "$ROOT$RECEIPT" ]] || return 0
    HAVE_RECEIPT=1
    local key value
    while IFS='=' read -r key value; do
        case "$key" in
            VERSION) OLD_VERSION=$value ;;
            PREFIX) OLD_PREFIX=$value ;;
            DATA_DIR) OLD_DATA_DIR=$value ;;
            SYSTEMD_DIR) OLD_SYSTEMD_DIR=$value ;;
            GUEST_ASSETS) OLD_GUEST=$value ;;
            FILE) check_path "$value" "receipt entry"; OLD_FILES+=("$value") ;;
        esac
    done < "$ROOT$RECEIPT"
}

resolve_settings() {
    PREFIX=${PREFIX:-${OLD_PREFIX:-$DEFAULT_PREFIX}}
    DATA_DIR=${DATA_DIR:-${OLD_DATA_DIR:-$DEFAULT_DATA_DIR}}
    SYSTEMD_DIR=${SYSTEMD_DIR:-${OLD_SYSTEMD_DIR:-$DEFAULT_SYSTEMD_DIR}}
    GUEST=${GUEST:-${OLD_GUEST:-1}}
    check_path "$PREFIX" --prefix
    check_path "$DATA_DIR" --data-dir
    check_path "$SYSTEMD_DIR" --systemd-dir
    PREFIX=${PREFIX%/}; DATA_DIR=${DATA_DIR%/}; SYSTEMD_DIR=${SYSTEMD_DIR%/}
    [[ -n "$PREFIX" && -n "$DATA_DIR" && -n "$SYSTEMD_DIR" ]] \
        || die "--prefix, --data-dir and --systemd-dir must not be /"
    [[ "$GUEST" == 0 || "$GUEST" == 1 ]] || die "invalid GUEST_ASSETS in $ROOT$RECEIPT"
    BINDIR=$PREFIX/bin
}

# Prints the removal command when kube-vm is managed by a .deb or .rpm package.
package_managed() {
    [[ -z "$ROOT" ]] || return 1
    if command -v dpkg-query >/dev/null 2>&1 \
        && [[ "$(dpkg-query -W -f='${db:Status-Status}' "$PACKAGE_NAME" 2>/dev/null)" == installed ]]; then
        echo "apt remove $PACKAGE_NAME"; return 0
    fi
    if command -v rpm >/dev/null 2>&1 && rpm -q "$PACKAGE_NAME" >/dev/null 2>&1; then
        echo "dnf remove $PACKAGE_NAME"; return 0
    fi
    return 1
}

preflight() {
    [[ "$(uname -s)" == Linux ]] || die "kube-vm requires Linux"
    if [[ -z "$ROOT" && "$(id -u)" -ne 0 ]]; then
        die "run as root (for example: sudo bash install.sh), or use --root to stage"
    fi
    local remove
    if remove=$(package_managed); then
        die "kube-vm is installed from a .deb/.rpm package; upgrade it with your package manager, or remove it first ($remove)"
    fi
    [[ "$MODE" != uninstall ]] || return 0

    case "$(uname -m)" in
        x86_64|amd64) ;;
        *) die "kube-vm requires an x86_64 (amd64) server; found $(uname -m)" ;;
    esac
    local cmd
    for cmd in tar sha256sum install mktemp sed; do
        command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
    done
    if [[ -z "$BUNDLE" ]]; then
        command -v curl >/dev/null 2>&1 || die "curl is required to download releases (or use --bundle)"
    fi
    if [[ -z "$ROOT" ]]; then
        [[ -c /dev/kvm ]] || warn "/dev/kvm not found: enable virtualisation (VT-x/AMD-V) and load the kvm module before running VMs"
        command -v docker >/dev/null 2>&1 || warn "docker not found: kube-vm-builder needs Docker Engine to build images"
        local major minor
        IFS=. read -r major minor _ <<< "$(uname -r)"
        major=${major%%[!0-9]*}; minor=${minor%%[!0-9]*}
        if (( ${major:-0} < 6 || (${major:-0} == 6 && ${minor:-0} < 6) )); then
            warn "kube-vm-switch requires Linux 6.6 or newer; found $(uname -r)"
        fi
    fi
}

systemd_live() {
    [[ -z "$ROOT" ]] && command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]
}

# True if version $1 is older than $2. Only the numeric part (e.g. 1.2.3 of
# v1.2.3-rc1) is compared; versions without one are never considered older.
version_lt() {
    local a=${1#v} b=${2#v}
    a=${a%%[-+~]*}; b=${b%%[-+~]*}
    [[ "$a" =~ ^[0-9]+(\.[0-9]+)*$ && "$b" =~ ^[0-9]+(\.[0-9]+)*$ && "$a" != "$b" ]] || return 1
    [[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)" == "$a" ]]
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
# $dst excludes $ROOT; installed paths are recorded in NEW_FILES.
install_file() {
    local mode=$1 src=$2 dst=$3 dir tmp
    dir=$ROOT$(dirname -- "$dst")
    [[ -d "$dir" ]] || install -d -m 0755 "$dir"
    tmp=$(mktemp "$dir/.$(basename -- "$dst").XXXXXX")
    install -m "$mode" "$src" "$tmp"
    if [[ "$dst" == "$SYSTEMD_DIR"/* && "$PREFIX" != "$DEFAULT_PREFIX" ]]; then
        # Point units at the chosen prefix. kube-vm-switchd's compiled-in BPF
        # object path assumes /usr/local, so pass it explicitly.
        sed -i -e "s|$DEFAULT_PREFIX/bin/kube-vm-switchd |$BINDIR/kube-vm-switchd --bpf-object $PREFIX/$SWITCH_BPF |" \
            -e "s|$DEFAULT_PREFIX/bin/|$BINDIR/|g" "$tmp"
    fi
    mv -f -- "$tmp" "$ROOT$dst"
    NEW_FILES+=("$dst")
}

write_receipt() {
    local version=$1 tmp f
    [[ -d "$ROOT$RECEIPT_DIR" ]] || install -d -m 0755 "$ROOT$RECEIPT_DIR"
    tmp=$(mktemp "$ROOT$RECEIPT.XXXXXX")
    {
        printf 'VERSION=%s\nPREFIX=%s\nDATA_DIR=%s\nSYSTEMD_DIR=%s\nGUEST_ASSETS=%s\n' \
            "$version" "$PREFIX" "$DATA_DIR" "$SYSTEMD_DIR" "$GUEST"
        for f in "${NEW_FILES[@]}"; do printf 'FILE=%s\n' "$f"; done
    } > "$tmp"
    chmod 0644 "$tmp"
    mv -f -- "$tmp" "$ROOT$RECEIPT"
}

remove_empty_dirs() {
    local d
    for d in "$@"; do
        if [[ -d "$ROOT$d" ]]; then
            rmdir --ignore-fail-on-non-empty -- "$ROOT$d"
        fi
    done
}

do_install() {
    load_receipt
    resolve_settings
    local installed=$HAVE_RECEIPT
    [[ -x "$ROOT$BINDIR/kube-vm" ]] && installed=1
    if [[ "$MODE" == upgrade && "$installed" == 0 ]]; then
        die "kube-vm is not installed in $ROOT$PREFIX; run without --upgrade to install it"
    fi

    local work
    work=$(mktemp -d)
    # shellcheck disable=SC2064
    trap "rm -rf -- '$work'" EXIT

    fetch_bundle "$work"
    tar -xzf "$work/$ASSET" -C "$work" --no-same-owner
    local src="$work/kube-vm-installer-linux-amd64" new_version
    [[ -f "$src/SHA256SUMS" ]] || die "bundle is missing SHA256SUMS"
    (cd "$src" && sha256sum --check --quiet SHA256SUMS) || die "bundle contents failed checksum verification"
    new_version=$(cat "$src/VERSION" 2>/dev/null || echo unknown)

    if [[ "$MODE" == upgrade && "$FORCE" == 0 && -n "$OLD_VERSION" ]]; then
        if [[ "$OLD_VERSION" == "$new_version" ]]; then
            log "kube-vm $OLD_VERSION is already installed and up to date"
            return 0
        fi
        if version_lt "$new_version" "$OLD_VERSION"; then
            die "refusing to downgrade kube-vm from $OLD_VERSION to $new_version (use --force)"
        fi
    fi
    if [[ "$installed" == 1 ]]; then
        log "Upgrading kube-vm ${OLD_VERSION:-(unknown version)} to $new_version"
    else
        log "Installing kube-vm $new_version"
    fi

    NEW_FILES=()
    local b u f
    for b in "${BINARIES[@]}"; do
        install_file 0755 "$src/bin/$b" "$BINDIR/$b"
    done
    install_file 0644 "$src/$SWITCH_BPF" "$PREFIX/$SWITCH_BPF"
    install_file 0755 "$src/install.sh" "$PREFIX/share/kube-vm-installer/install.sh"
    log "Installed binaries to $ROOT$BINDIR"

    for u in "${UNITS[@]}"; do
        install_file 0644 "$src/systemd/$u" "$SYSTEMD_DIR/$u"
    done
    log "Installed systemd units to $ROOT$SYSTEMD_DIR"

    if [[ "$DO_CONFIG" == 1 ]]; then
        if [[ -e "$CONFIG" ]]; then
            log "Keeping existing configuration $CONFIG"
        else
            log "Initialising configuration with 'kube-vm config init'"
            if [[ "$DATA_DIR" == "$DEFAULT_DATA_DIR" ]]; then
                "$BINDIR/kube-vm" config init
            else
                "$BINDIR/kube-vm" config init --data-dir "$DATA_DIR"
            fi
        fi
    fi

    if [[ "$GUEST" == 1 ]]; then
        for f in "$DATA_DIR" "$DATA_DIR/kernels" "$DATA_DIR/ramdisks"; do
            [[ -d "$ROOT$f" ]] || install -d -m 0700 "$ROOT$f"
        done
        for f in "$src"/kernels/* "$src"/ramdisks/*; do
            if [[ -f "$f" ]]; then
                install_file 0644 "$f" "$DATA_DIR/$(basename -- "$(dirname -- "$f")")/$(basename -- "$f")"
            fi
        done
        log "Installed kube-vm-init kernel and initramfs images to $ROOT$DATA_DIR"
    fi

    # Remove files of the previous installation that this one no longer ships
    # (e.g. an older kernel, or files left behind by a changed --prefix).
    local old new stale
    for old in "${OLD_FILES[@]}"; do
        stale=1
        for new in "${NEW_FILES[@]}"; do
            if [[ "$old" == "$new" ]]; then stale=0; break; fi
        done
        if [[ "$stale" == 1 && -e "$ROOT$old" ]]; then
            rm -f -- "$ROOT$old"
            log "Removed obsolete $ROOT$old"
        fi
    done
    write_receipt "$new_version"

    if systemd_live; then
        systemctl daemon-reload
        if [[ "$DO_START" == 1 ]]; then
            if [[ "$installed" == 1 ]]; then
                # Keep the administrator's enablement choices; restart only
                # services that are running.
                systemctl try-restart kube-vm.service kube-vm-builder.service kube-vm-switch.service
                log "Restarted running kube-vm services"
            else
                systemctl enable kube-vm.service kube-vm-builder.service kube-vm.target
                systemctl restart kube-vm.target
                log "Started kube-vm.target"
            fi
        fi
    elif [[ -z "$ROOT" ]]; then
        warn "systemd not detected; start kube-vm and kube-vm-builder manually"
    fi

    if [[ -z "$ROOT" && ! -e "$SWITCH_CONF" ]]; then
        log "To use kube-vm-switch, write UPLINK=<interface> to $SWITCH_CONF, then run: systemctl enable --now kube-vm-switch.service"
    fi
    log "Done. Web UI: https://127.0.0.1:9090 (token and TLS paths are in $CONFIG)"
}

do_uninstall() {
    load_receipt
    resolve_settings
    local files=() f b u
    if [[ "$HAVE_RECEIPT" == 1 ]]; then
        files=("${OLD_FILES[@]}")
    else
        # Installed by an installer version that did not write a receipt.
        for b in "${BINARIES[@]}"; do files+=("$BINDIR/$b"); done
        for u in "${UNITS[@]}"; do files+=("$SYSTEMD_DIR/$u"); done
        files+=("$PREFIX/$SWITCH_BPF" "$PREFIX/share/kube-vm-installer/install.sh")
        for f in "$ROOT$DATA_DIR"/kernels/linux-*-amd64 "$ROOT$DATA_DIR"/ramdisks/initramfs*.cpio.gz; do
            if [[ -f "$f" ]]; then files+=("${f#"$ROOT"}"); fi
        done
        local found=0
        for f in "${files[@]}"; do
            if [[ -e "$ROOT$f" ]]; then found=1; fi
        done
        if [[ "$found" == 0 && "$PURGE" == 0 ]]; then
            log "kube-vm is not installed in $ROOT$PREFIX; nothing to do"
            return 0
        fi
    fi

    if systemd_live; then
        log "Stopping and disabling kube-vm services"
        systemctl disable --now "${UNITS[@]}" >/dev/null 2>&1 || true
    fi

    for f in "${files[@]}"; do
        rm -f -- "$ROOT$f"
    done
    remove_empty_dirs "$DATA_DIR/kernels" "$DATA_DIR/ramdisks" "$PREFIX/lib/kube-vm-switch" \
        "$PREFIX/share/kube-vm-installer"
    rm -f -- "$ROOT$RECEIPT"
    remove_empty_dirs "$RECEIPT_DIR"
    log "Removed kube-vm ${OLD_VERSION}"

    if systemd_live; then
        systemctl daemon-reload
        systemctl reset-failed "${UNITS[@]}" >/dev/null 2>&1 || true
    fi

    if [[ "$PURGE" == 1 ]]; then
        rm -rf -- "$ROOT$CONFIG_DIR" "$ROOT$SWITCH_CONF" "$ROOT$DATA_DIR"
        log "Purged $ROOT$CONFIG_DIR, $ROOT$SWITCH_CONF and $ROOT$DATA_DIR"
    else
        log "Kept configuration ($CONFIG_DIR, $SWITCH_CONF) and data ($DATA_DIR); use --uninstall --purge to delete them"
    fi
}

main() {
    parse_args "$@"
    preflight
    if [[ "$MODE" == uninstall ]]; then
        do_uninstall
    else
        do_install
    fi
}

main "$@"

