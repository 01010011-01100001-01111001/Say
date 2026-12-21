# Packaging and Installers

`scripts/build-installers.py` cross-compiles the `say` compiler with
Zig 0.17.1 and produces release artifacts for Linux (x86_64 and
aarch64), Arch Linux/Arch Linux ARM, and Windows (x86_64 and aarch64).
The same script is run by the CI `Installers and packages` job and by
`.github/workflows/release.yml` (tags `v*` or manual dispatch).

## Release artifacts

For a tag such as `v0.1.0-beta` (tag without `v` is `0.1.0-beta`):

| Artifact | Platform / format |
|---|---|
| `say-0.1.0-beta-linux-x86_64.tar.gz` / `...-aarch64.tar.gz` | Generic Linux static (musl) archive with `install.sh` |
| `say_0.1.0~beta_amd64.deb` / `..._arm64.deb` | Debian / Ubuntu package |
| `say-0.1.0-1.beta.x86_64.rpm` / `...aarch64.rpm` | Fedora / RHEL / openSUSE package |
| `say-0.1.0beta-1-x86_64.pkg.tar.zst` / `...aarch64...` | Arch Linux / Arch Linux ARM package |
| `say-0.1.0_beta-r0-x86_64.apk` / `...aarch64.apk` | Alpine Linux package (unsigned; use `--allow-untrusted`) |
| `say-0.1.0-beta-windows-x86_64-setup.exe` / `...aarch64-setup.exe` | Windows NSIS installer |
| `say-0.1.0-beta-windows-x86_64.zip` / `...aarch64.zip` | Windows portable archive |
| `say-install-0.1.0-beta.sh` | Remote Linux installer script for the release |
| `SHA256SUMS` | Checksums for every artifact |

The Linux binaries are statically linked (musl) and run without a
particular glibc version. The `say` compiler performs interpreted runs
standalone; the native backend (`say build`, `say run --native`)
additionally invokes **Zig 0.17.1** from `PATH` to compile generated
Zig sources.

## Installing on Linux

### Debian / Ubuntu

```sh
sudo apt install ./say_0.1.0~beta_amd64.deb
# or: sudo dpkg -i say_0.1.0~beta_amd64.deb
```

Use `..._arm64.deb` on aarch64.

### Fedora / RHEL / openSUSE

```sh
sudo dnf install ./say-0.1.0-1.beta.x86_64.rpm
# or: sudo rpm -i say-0.1.0-1.beta.x86_64.rpm
```

### Arch Linux / Arch Linux ARM

```sh
sudo pacman -U say-0.1.0beta-1-x86_64.pkg.tar.zst
# Arch Linux ARM: sudo pacman -U say-0.1.0beta-1-aarch64.pkg.tar.zst
```

### Alpine Linux

```sh
sudo apk add --allow-untrusted ./say-0.1.0_beta-r0-x86_64.apk
```

### Any Linux distribution (generic tarball / script)

```sh
tar -xzf say-0.1.0-beta-linux-x86_64.tar.gz
./say-0.1.0-beta-linux-x86_64/install.sh            # ~/.local if non-root, /usr/local if root
./say-0.1.0-beta-linux-x86_64/install.sh --prefix /opt/say
```

Or download and install in one step (curl or wget required):

```sh
sh say-install-0.1.0-beta.sh
sh say-install-0.1.0-beta.sh --prefix "$HOME/.local"
```

The generic archive also works on Alpine and other musl-based distros.

## Installing on Windows

1. Run `say-0.1.0-beta-windows-x86_64-setup.exe` (or the `aarch64`
   setup on Windows ARM64). The installer installs `say.exe` under
   `%ProgramFiles%\SAY`, adds the directory to the machine `PATH`, and
   registers an uninstaller in Add/Remove Programs.
2. Or extract the portable `.zip` and run `say.exe` from any directory.

## Signing and trust

The generated packages and installers are currently **unsigned**:
there is no release code-signing key in the repository. Windows
SmartScreen may warn about the NSIS `.exe`; Alpine requires
`--allow-untrusted` unless you sign the `.apk` yourself. Verify artifact
integrity against `SHA256SUMS` before installing. Adding release signing
will require a separate workflow with a protected signing secret.

## Building locally

Requires Zig 0.17.1. RPM and Windows setup builds additionally require
`rpmbuild` and `makensis` (NSIS); skip them with `--skip-rpm` /
`--skip-windows-installer` when testing other formats.

```sh
python3 scripts/build-installers.py --dist dist --tag v0.1.0-beta
# local subset without rpmbuild/NSIS:
python3 scripts/build-installers.py --dist dist --tag v0.1.0-beta \
  --skip-rpm --skip-windows-installer
```

The release workflow builds every artifact, verifies `SHA256SUMS`, and
attaches them to the GitHub release (or creates the release for a tag).
