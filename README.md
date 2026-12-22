# kube-vm installer

This repository builds and installs [kube-vm](https://github.com/kube-vm-project/kube-vm)
and its companion projects on Linux x86_64 (amd64) servers.

## What gets installed

| Component | Files |
| --- | --- |
| kube-vm | `kube-vm` (the server) and `kubevmctl` (the command-line client) |
| [kube-vm-builder](https://github.com/kube-vm-project/kube-vm-builder) | `kube-vm-builder`, which builds and signs VM images from Docker images |
| [kube-vm-switch](https://github.com/kube-vm-project/kube-vm-switch) | `kube-vm-switchd` (a layer-2 switch for VMs), `kube-vm-switchctl` and the `switch.bpf.o` BPF program |
| [kube-vm-init](https://github.com/kube-vm-project/kube-vm-init) | Stock and Shirudo guest kernels and initramfs images |
| systemd units | `kube-vm.service`, `kube-vm-builder.service`, `kube-vm-switch.service` and `kube-vm.target` |

The install script and native packages include `kernels/linux-shirudo-amd64`
and `ramdisks/initramfs-shirudo.cpio.gz` under `/var/lib/kube-vm` alongside
the stock images. This does not change the default guest boot configuration.
For Shirudo, download `shirudo-runtime.tar.gz` and `shirudo-runtime.tar.gz.sha256`
from the **same installer release** and verify with
`sha256sum --check shirudo-runtime.tar.gz.sha256`. The runtime is not installed
on the host. See the [Shirudo setup guide](https://github.com/kube-vm-project/kube-vm-init/blob/main/shirudo/README.md).

## Before you start

You will need:

- a Linux x86_64 server with hardware virtualisation enabled (`/dev/kvm` must exist);
- systemd;
- Docker Engine, which kube-vm-builder uses to build images;
- Linux 6.6 or newer if you want to use kube-vm-switch;
- `curl`, if you use the install script.

## Choose an installation method

There are two ways to install kube-vm. Pick **one** of them and stick with it.

- **Packages (`.deb` or `.rpm`)** suit servers managed with `apt` or `dnf`.
  Upgrades and removal go through your package manager as normal.
- **The install script** works on any Linux x86_64 distribution and lets you
  choose where files go.

The two methods cannot be mixed: the packages refuse to install over a
script installation, and the script refuses to touch a package installation.
To switch, remove kube-vm with the method you used to install it first.

## Method 1: install with a package

Every release publishes `kube-vm-linux-amd64.deb` and `kube-vm-linux-amd64.rpm`,
each with a `.sha256` checksum file.

### Install

On Debian or Ubuntu:

```sh
curl -fsSLO https://github.com/kube-vm-project/installer/releases/latest/download/kube-vm-linux-amd64.deb
sudo apt install ./kube-vm-linux-amd64.deb
```

On Fedora, RHEL, Rocky Linux or AlmaLinux:

```sh
curl -fsSLO https://github.com/kube-vm-project/installer/releases/latest/download/kube-vm-linux-amd64.rpm
sudo dnf install ./kube-vm-linux-amd64.rpm
```

The package installs the programs in `/usr/bin`, the BPF program in
`/usr/lib/kube-vm-switch`, the systemd units in `/usr/lib/systemd/system` and
the guest images in `/var/lib/kube-vm`. It then creates
`/etc/kube-vm/config.json` (if it does not already exist) and starts
`kube-vm.target`. To install without enabling or starting any services, set
`KUBE_VM_NO_START=1`, for example `sudo KUBE_VM_NO_START=1 apt install ./kube-vm-linux-amd64.deb`.

### Upgrade

Download the newer package and install it in the same way:

```sh
sudo apt install ./kube-vm-linux-amd64.deb      # Debian or Ubuntu
sudo dnf upgrade ./kube-vm-linux-amd64.rpm      # Fedora and RHEL family
```

Your configuration is kept. Services that were running are restarted, and
services you have disabled stay disabled.

### Remove

```sh
sudo apt remove kube-vm      # Debian or Ubuntu
sudo dnf remove kube-vm      # Fedora and RHEL family
```

This stops the services and removes the programs, but keeps your configuration
(`/etc/kube-vm`, `/etc/kube-vm-switch.conf`) and data (`/var/lib/kube-vm`).

To remove **everything**, including all VM disks, on Debian or Ubuntu run
`sudo apt purge kube-vm`. On the Fedora and RHEL family, delete those
directories by hand after removing the package.

## Method 2: install with the script

### Install

```sh
curl -fsSL https://github.com/kube-vm-project/installer/releases/latest/download/install.sh | sudo bash
```

To install a particular release, or to see all of the options, download the
script first:

```sh
curl -fsSLO https://github.com/kube-vm-project/installer/releases/latest/download/install.sh
sudo bash install.sh --version v0.1.0
sudo bash install.sh --help
```

The script:

1. checks the server is Linux x86_64, and warns you if `/dev/kvm`, Docker or a
   new enough kernel is missing;
2. downloads `kube-vm-installer-linux-amd64.tar.gz` and verifies its SHA-256
   checksums;
3. installs the programs into `/usr/local/bin` and the BPF program into
   `/usr/local/lib/kube-vm-switch`;
4. installs the systemd units into `/etc/systemd/system`;
5. runs `kube-vm config init` if `/etc/kube-vm/config.json` does not exist
   (an existing configuration is never replaced);
6. installs the guest kernels into `/var/lib/kube-vm/kernels` and the initramfs
   images into `/var/lib/kube-vm/ramdisks`;
7. enables and starts `kube-vm.target`;
8. keeps a copy of itself at `/usr/local/share/kube-vm-installer/install.sh`,
   and records what it installed in `/var/lib/kube-vm-installer/receipt`, so
   that upgrades and removal know exactly which files are involved.

### Upgrade

```sh
sudo bash /usr/local/share/kube-vm-installer/install.sh --upgrade
```

or, without the local copy:

```sh
curl -fsSL https://github.com/kube-vm-project/installer/releases/latest/download/install.sh | sudo bash -s -- --upgrade
```

An upgrade:

- reuses the settings from the original installation, such as `--prefix`, so
  you do not need to repeat them;
- does nothing if the latest version is already installed;
- refuses to install an older version unless you add `--force`;
- removes files that the new release no longer ships, such as an old kernel;
- restarts the services that were running, and leaves disabled services
  disabled.

Add `--version TAG` to upgrade to a particular release rather than the latest.
Running the script without `--upgrade` also upgrades an existing installation,
but always reinstalls, even when the version has not changed.

### Uninstall

```sh
sudo bash /usr/local/share/kube-vm-installer/install.sh --uninstall
```

This stops and disables the services and removes every file the script
installed. Your configuration (`/etc/kube-vm`, `/etc/kube-vm-switch.conf`) and
data (`/var/lib/kube-vm`) are kept, so you can reinstall later without losing
anything.

To remove **everything**, including all VM disks:

```sh
sudo bash /usr/local/share/kube-vm-installer/install.sh --uninstall --purge
```

### Script options

| Option | What it does |
| --- | --- |
| `--version TAG` | Install a particular release (default: the latest) |
| `--upgrade` | Upgrade an existing installation (see above) |
| `--force` | With `--upgrade`, reinstall the same version or allow a downgrade |
| `--uninstall` | Remove kube-vm, keeping configuration and data |
| `--purge` | With `--uninstall`, also delete configuration and data |
| `--bundle FILE` | Install from a downloaded bundle, for servers without internet access |
| `--prefix DIR` | Install programs under `DIR` instead of `/usr/local` |
| `--data-dir DIR` | Keep kube-vm data in `DIR` instead of `/var/lib/kube-vm` |
| `--systemd-dir DIR` | Install the systemd units into `DIR` instead of `/etc/systemd/system` |
| `--no-start` | Do not enable, start or restart any services |
| `--no-config` | Do not create a configuration file |
| `--no-guest-assets` | Skip both stock and Shirudo kernels and initramfs images |
| `--guest-assets` | Install the guest images again after an earlier `--no-guest-assets` |

To install on a server without internet access, download
`kube-vm-installer-linux-amd64.tar.gz` and its `.sha256` file on another
machine (for example with `gh release download -R kube-vm-project/installer`),
copy them across, then run `sudo bash install.sh --bundle kube-vm-installer-linux-amd64.tar.gz`.

## After installation

Open `https://127.0.0.1:9090` in a browser. The API token and TLS certificate
paths are in `/etc/kube-vm/config.json`. See the kube-vm documentation for
configuration details.

### Turning on kube-vm-switch

kube-vm-switch is installed but **not** started, because it needs to know which
network interface to use as its uplink. To turn it on:

```sh
echo 'UPLINK=eth0' | sudo tee /etc/kube-vm-switch.conf   # replace eth0 with your interface
sudo systemctl enable --now kube-vm-switch.service
```

The uplink must be an Ethernet interface that is already up and not part of a
bridge. Read the kube-vm-switch documentation before using it on a production
network.

## Building releases

### GitHub Actions

| Workflow | Trigger | What it does |
| --- | --- | --- |
| [CI](.github/workflows/ci.yml) | Push to `main`, pull requests | Runs ShellCheck and the installer tests. |
| [Build and release](.github/workflows/release.yml) | A `v*` tag, or a manual run | Builds the components, packages and smoke-tests them, and on tags publishes a GitHub release. |

The source repositories are private, so the build workflow needs a repository
secret called **`KUBE_VM_PROJECT_TOKEN`**. This must be a fine-grained personal
access token (or GitHub App token) with **Contents: read** access to
`kube-vm-project/kube-vm`, `kube-vm-project/kube-vm-builder`,
`kube-vm-project/kube-vm-switch` and `kube-vm-project/kube-vm-init` (and any
other private `kube-vm-project` Go modules they depend on). The default
`GITHUB_TOKEN` cannot read other private repositories.

Optional repository variables choose what is built. `KUBE_VM_REF`,
`KUBE_VM_BUILDER_REF` and `KUBE_VM_INIT_REF` default to `main`.
`KUBE_VM_SWITCH_REF` defaults to the `kube-vm-switch` repository's default
branch. `KERNEL_VERSION` defaults to `7.4`. Manual runs can override each
of these variables.

To publish a release, push a tag:

```sh
git tag v0.1.0 && git push origin v0.1.0
```

Building the kube-vm-init kernel can take several hours on a standard runner.

### Building and testing locally

The bundle is assembled from the build output of each component. Each
component directory holds `bin/`, `systemd/` and (for kube-vm-switch) `lib/`:

```sh
bash scripts/package-bundle.sh --version v0.1.0 \
  --component kube-vm-out --component kube-vm-builder-out --component kube-vm-switch-out \
  --init-assets kube-vm-init/output --out dist
```

The `.deb` and `.rpm` packages are then built from the bundle with
[nfpm](https://nfpm.goreleaser.com/):

```sh
bash scripts/package-native.sh --bundle dist/kube-vm-installer-linux-amd64.tar.gz --out dist
```

To run the tests:

```sh
bash tests/install_test.sh
bash tests/package_test.sh                          # needs nfpm
KUBE_VM_PACKAGE_E2E=1 bash tests/package_test.sh    # also installs the packages in Debian and Fedora containers
```
