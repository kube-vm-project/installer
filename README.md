# installer

Builds [kube-vm](https://github.com/kube-vm-project/kube-vm) and
[kube-vm-init](https://github.com/kube-vm-project/kube-vm-init) and installs
them on Linux x86_64 (amd64) servers.

## Install on a server

Requirements: a Linux x86_64 host with virtualisation enabled (`/dev/kvm`),
systemd, `curl`, and Docker Engine for the image builder.

```sh
curl -fsSL https://github.com/kube-vm-project/installer/releases/latest/download/install.sh | sudo bash
```

Install a specific release, or pass other options:

```sh
curl -fsSLO https://github.com/kube-vm-project/installer/releases/latest/download/install.sh
sudo bash install.sh --version v0.1.0
sudo bash install.sh --help
```

The installer:

1. checks the host is Linux x86_64 (and warns if `/dev/kvm` or Docker is missing);
2. downloads `kube-vm-installer-linux-amd64.tar.gz` from this repository's
   releases and verifies its SHA-256 checksums;
3. installs `kube-vm`, `kubevmctl` and `kube-vm-builder` into `/usr/local/bin`;
4. runs `kube-vm config init` if `/etc/kube-vm/config.json` does not exist
   (existing configuration is never replaced);
5. installs the kube-vm-init kernel into `/var/lib/kube-vm/kernels` and the
   initramfs images into `/var/lib/kube-vm/ramdisks`;
6. installs the systemd units, then enables and (re)starts `kube-vm.target`.

Re-running the installer upgrades an existing installation in place. Useful
options: `--prefix DIR`, `--data-dir DIR`, `--no-start`, `--no-config`,
`--no-guest-assets`, and `--bundle FILE` to install from a local bundle (for
air-gapped hosts or when release assets are not publicly downloadable, e.g.
`gh release download -R kube-vm-project/installer`).

After installation, open `https://127.0.0.1:9090`; the API token and TLS
certificate paths are in `/etc/kube-vm/config.json`. See the kube-vm
documentation for configuration details.

## GitHub Actions

| Workflow | Trigger | What it does |
| --- | --- | --- |
| [CI](.github/workflows/ci.yml) | push to `main`, pull requests | ShellCheck and installer tests (`tests/install_test.sh`). |
| [Build and release](.github/workflows/release.yml) | `v*` tag push, manual run | Builds kube-vm (`make build build-builder`) and kube-vm-init (`shirudo/build.sh build`), packages the bundle, smoke-tests `install.sh` on the runner, and on tags publishes a GitHub release with the bundle, its checksum and `install.sh`. |

### Setup

kube-vm and kube-vm-init are private, so the build workflow needs a repository
secret named **`KUBE_VM_PROJECT_TOKEN`**: a fine-grained personal access token
(or GitHub App token) with **Contents: read** on `kube-vm-project/kube-vm` and
`kube-vm-project/kube-vm-init` (and any other private `kube-vm-project` Go
modules they depend on). The default `GITHUB_TOKEN` cannot read other private
repositories.

Optional repository variables select what is built: `KUBE_VM_REF`,
`KUBE_VM_INIT_REF` (default `main`) and `KERNEL_VERSION` (default `7.3.6`).
Manual runs can override each of them.

To release, push a tag:

```sh
git tag v0.1.0 && git push origin v0.1.0
```

The kube-vm-init kernel build can take several hours on a standard runner.

### Local packaging and testing

```sh
bash tests/install_test.sh
bash scripts/package-bundle.sh --help
```
