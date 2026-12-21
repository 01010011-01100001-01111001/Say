#!/usr/bin/env python3
"""Build cross-platform SAY release archives and installers.

This script is used by CI (packaging job and release workflow) and can be
run locally with Zig 0.17.1 available. It cross-compiles the `say` compiler
and produces:

  * Linux x86_64/aarch64 static (musl) tarballs with an install.sh script
  * Debian/Ubuntu .deb packages
  * Fedora/RHEL/openSUSE .rpm packages (needs rpmbuild)
  * Arch Linux/Arch Linux ARM .pkg.tar.zst packages
  * Alpine .apk packages (unsigned; install with --allow-untrusted)
  * Windows x86_64/aarch64 portable zips and NSIS setup .exe (needs makensis)
  * A generated remote Linux install script and SHA256SUMS
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HOMEPAGE = "https://github.com/01010011-01100001-01111001/Say"
MTIME = 0

LINUX_TARGETS = [
    ("linux-x86_64", "x86_64-linux-musl", "x86_64", "amd64"),
    ("linux-aarch64", "aarch64-linux-musl", "aarch64", "arm64"),
]
WINDOWS_TARGETS = [
    ("windows-x86_64", "x86_64-windows-gnu", "x86_64"),
    ("windows-aarch64", "aarch64-windows-gnu", "aarch64"),
]


def run(cmd: list[str], **kwargs) -> None:
    printable = " ".join(str(c) for c in cmd)
    print(f"+ {printable}", flush=True)
    subprocess.run(cmd, check=True, **kwargs)


def display_path(path: Path) -> str:
    try:
        return str(path.relative_to(REPO))
    except ValueError:
        return str(path)


def detect_version() -> str:
    root_zig = (REPO / "src" / "root.zig").read_text(encoding="utf-8")
    match = re.search(r'pub const version = "([^"]+)"', root_zig)
    if not match:
        raise SystemExit("could not read compiler version from src/root.zig")
    return match.group(1)


def split_prerelease(raw_version: str) -> tuple[str, str]:
    if "-" in raw_version:
        base, pre = raw_version.split("-", 1)
        return base, pre
    return raw_version, ""


def tar_add_dir(tar: tarfile.TarFile, name: str, mode: int = 0o755) -> None:
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = MTIME
    tar.addfile(info)


def tar_add_file(tar: tarfile.TarFile, src: Path, arcname: str, mode: int) -> None:
    info = tarfile.TarInfo(arcname)
    data = src.read_bytes()
    info.size = len(data)
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = MTIME
    tar.addfile(info, io.BytesIO(data))


def tar_add_bytes(tar: tarfile.TarFile, data: bytes, arcname: str, mode: int) -> None:
    info = tarfile.TarInfo(arcname)
    info.size = len(data)
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = MTIME
    tar.addfile(info, io.BytesIO(data))


def make_tar_gz_bytes(files: list[tuple[str, Path, int]], dirs: list[str]) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tar:
        tar_add_dir(tar, "./")
        for d in dirs:
            tar_add_dir(tar, d)
        for arcname, src, mode in files:
            tar_add_file(tar, src, arcname, mode)
    return buf.getvalue()


def write_ar(path: Path, members: list[tuple[str, bytes]]) -> None:
    with path.open("wb") as f:
        f.write(b"!<arch>\n")
        for name, data in members:
            if len(name) > 16:
                raise SystemExit(f"ar member name too long: {name}")
            header = (
                f"{name:<16}"
                f"{MTIME:<12}"
                f"{0:<6}"
                f"{0:<6}"
                f"{'100644':<8}"
                f"{len(data):<10}`\n"
            )
            f.write(header.encode("ascii"))
            f.write(data)
            if len(data) % 2:
                f.write(b"\n")


def build_linux_generic(
    platform: str,
    raw_version: str,
    binary: Path,
    license_file: Path,
    install_script: Path,
    dist: Path,
) -> None:
    archive = dist / f"say-{raw_version}-{platform}.tar.gz"
    top = f"say-{raw_version}-{platform}"
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        tar_add_dir(tar, f"{top}/")
        tar_add_file(tar, binary, f"{top}/say", 0o755)
        tar_add_file(tar, install_script, f"{top}/install.sh", 0o755)
        tar_add_file(tar, license_file, f"{top}/LICENSE", 0o644)
    archive.write_bytes(buf.getvalue())
    print(f"wrote {display_path(archive)}")


def build_deb(
    arch: str,
    deb_arch: str,
    raw_version: str,
    binary: Path,
    license_file: Path,
    dist: Path,
) -> None:
    deb_version = raw_version.replace("-", "~")
    control = (
        "Package: say\n"
        f"Version: {deb_version}\n"
        "Section: devel\n"
        "Priority: optional\n"
        f"Architecture: {deb_arch}\n"
        "Maintainer: SAY Project\n"
        f"Homepage: {HOMEPAGE}\n"
        "Description: Agent-native systems programming language\n"
        " SAY is an agent-native systems programming language implemented in Zig\n"
        " with a machine-readable Agent IR and native executable output.\n"
    )
    data_files = [
        ("./usr/bin/say", binary, 0o755),
        ("./usr/share/doc/say/copyright", license_file, 0o644),
    ]
    data_dirs = [
        "./usr/",
        "./usr/bin/",
        "./usr/share/",
        "./usr/share/doc/",
        "./usr/share/doc/say/",
    ]
    data_tar = make_tar_gz_bytes(data_files, data_dirs)
    md5 = hashlib.md5(binary.read_bytes()).hexdigest()
    md5_license = hashlib.md5(license_file.read_bytes()).hexdigest()
    md5sums = (
        f"{md5}  usr/bin/say\n"
        f"{md5_license}  usr/share/doc/say/copyright\n"
    )
    ctrl_buf = io.BytesIO()
    with tarfile.open(fileobj=ctrl_buf, mode="w:gz") as tar:
        tar_add_dir(tar, "./")
        tar_add_bytes(tar, control.encode("utf-8"), "./control", 0o644)
        tar_add_bytes(tar, md5sums.encode("utf-8"), "./md5sums", 0o644)
    out = dist / f"say_{deb_version}_{deb_arch}.deb"
    write_ar(
        out,
        [
            ("debian-binary", b"2.0\n"),
            ("control.tar.gz", ctrl_buf.getvalue()),
            ("data.tar.gz", data_tar),
        ],
    )
    print(f"wrote {display_path(out)}")


def build_arch_pkg(
    arch: str,
    raw_version: str,
    binary: Path,
    license_file: Path,
    dist: Path,
) -> None:
    if shutil.which("tar") is None:
        raise SystemExit("tar is required to build Arch packages")
    pkgver = raw_version.replace("-", "")
    pkgrel = "1"
    with tempfile.TemporaryDirectory(prefix="say-arch-") as td:
        stage = Path(td) / "stage"
        (stage / "usr" / "bin").mkdir(parents=True)
        (stage / "usr" / "share" / "licenses" / "say").mkdir(parents=True)
        shutil.copy2(binary, stage / "usr" / "bin" / "say")
        os.chmod(stage / "usr" / "bin" / "say", 0o755)
        shutil.copy2(license_file, stage / "usr" / "share" / "licenses" / "say" / "LICENSE")
        total_size = (binary.stat().st_size) + (license_file.stat().st_size)
        pkginfo = (
            "pkgname = say\n"
            "pkgbase = say\n"
            f"pkgver = {pkgver}-{pkgrel}\n"
            "pkgdesc = Agent-native systems programming language\n"
            f"url = {HOMEPAGE}\n"
            f"builddate = {int(time.time())}\n"
            "packager = SAY Project\n"
            f"size = {total_size}\n"
            f"arch = {arch}\n"
            "license = Apache-2.0\n"
        )
        (stage / ".PKGINFO").write_text(pkginfo, encoding="utf-8")
        out = dist / f"say-{pkgver}-{pkgrel}-{arch}.pkg.tar.zst"
        run(
            [
                "tar",
                "--zstd",
                "--sort=name",
                f"--mtime=@{MTIME}",
                "--owner=0",
                "--group=0",
                "--numeric-owner",
                "-cf",
                str(out),
                "-C",
                str(stage),
                ".PKGINFO",
                "usr",
            ]
        )
        print(f"wrote {display_path(out)}")


def build_apk(
    arch: str,
    raw_version: str,
    binary: Path,
    license_file: Path,
    dist: Path,
) -> None:
    apkver = raw_version.replace("-", "_")
    total_size = binary.stat().st_size + license_file.stat().st_size
    pkginfo = (
        "pkgname = say\n"
        f"pkgver = {apkver}\n"
        "pkgdesc = Agent-native systems programming language\n"
        f"url = {HOMEPAGE}\n"
        f"builddate = {int(time.time())}\n"
        "packager = SAY Project\n"
        f"size = {total_size}\n"
        f"arch = {arch}\n"
        "license = Apache-2.0\n"
    )
    out = dist / f"say-{apkver}-r0-{arch}.apk"
    with out.open("wb") as raw_f:
        with gzip.GzipFile(fileobj=raw_f, mode="wb", mtime=MTIME, filename="") as gz:
            with tarfile.open(fileobj=gz, mode="w") as tar:
                tar_add_dir(tar, "./")
                tar_add_bytes(tar, pkginfo.encode("utf-8"), ".PKGINFO", 0o644)
                tar_add_dir(tar, "usr/")
                tar_add_dir(tar, "usr/bin/")
                tar_add_file(tar, binary, "usr/bin/say", 0o755)
                tar_add_dir(tar, "usr/share/")
                tar_add_dir(tar, "usr/share/licenses/")
                tar_add_dir(tar, "usr/share/licenses/say/")
                tar_add_file(tar, license_file, "usr/share/licenses/say/LICENSE", 0o644)
    print(f"wrote {display_path(out)}")


def build_rpm(
    arch: str,
    raw_version: str,
    binary: Path,
    license_file: Path,
    dist: Path,
    skip_rpm: bool,
) -> None:
    if skip_rpm:
        return
    if shutil.which("rpmbuild") is None:
        raise SystemExit("rpmbuild is required to build .rpm packages (use --skip-rpm to skip)")
    base_version, pre = split_prerelease(raw_version)
    release = f"1.{pre}" if pre else "1"
    spec = (
        "Name: say\n"
        f"Version: {base_version}\n"
        f"Release: {release}\n"
        "Summary: Agent-native systems programming language\n"
        "License: Apache-2.0\n"
        f"URL: {HOMEPAGE}\n"
        "AutoReqProv: no\n"
        "%description\n"
        "SAY is an agent-native systems programming language implemented in Zig\n"
        "with a machine-readable Agent IR and native executable output.\n"
        "%prep\n"
        "%build\n"
        "%install\n"
        f'install -Dm0755 "{binary}" "%{{buildroot}}/usr/bin/say"\n'
        f'install -Dm0644 "{license_file}" "%{{buildroot}}/usr/share/licenses/say/LICENSE"\n'
        "%files\n"
        "/usr/bin/say\n"
        "/usr/share/licenses/say/LICENSE\n"
    )
    with tempfile.TemporaryDirectory(prefix="say-rpm-") as td:
        topdir = Path(td)
        (topdir / "SPECS").mkdir()
        spec_path = topdir / "SPECS" / "say.spec"
        spec_path.write_text(spec, encoding="utf-8")
        out_rpm_dir = topdir / "RPMS"
        run(
            [
                "rpmbuild",
                "-bb",
                "--target",
                arch,
                "--define",
                f"_topdir {topdir}",
                "--define",
                f"_rpmdir {out_rpm_dir}",
                str(spec_path),
            ]
        )
        produced = list(out_rpm_dir.glob(f"{arch}/*.rpm"))
        if not produced:
            produced = list(out_rpm_dir.glob("**/*.rpm"))
        if len(produced) != 1:
            raise SystemExit(f"expected one rpm from rpmbuild, found: {produced}")
        dest = dist / produced[0].name
        shutil.copy2(produced[0], dest)
        print(f"wrote {display_path(dest)}")


def build_windows_zip(
    platform: str,
    raw_version: str,
    exe: Path,
    license_file: Path,
    dist: Path,
) -> None:
    out = dist / f"say-{raw_version}-{platform}.zip"
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path, arcname, mode in [
            (exe, "say.exe", 0o755),
            (license_file, "LICENSE", 0o644),
        ]:
            info = zipfile.ZipInfo(arcname, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = mode << 16
            zf.writestr(info, path.read_bytes())
    print(f"wrote {display_path(out)}")


def build_windows_installer(
    platform: str,
    raw_version: str,
    version: str,
    exe: Path,
    license_file: Path,
    dist: Path,
    skip_windows_installer: bool,
) -> None:
    if skip_windows_installer:
        return
    if shutil.which("makensis") is None:
        raise SystemExit("makensis (NSIS) is required to build Windows setup.exe (use --skip-windows-installer to skip)")
    out = dist / f"say-{raw_version}-{platform}-setup.exe"
    nsi = REPO / "packaging" / "windows" / "say.nsi"
    run(
        [
            "makensis",
            f"-DVERSION={version}",
            f"-DBINARY={exe}",
            f"-DLICENSE={license_file}",
            f"-DOUTFILE={out}",
            str(nsi),
        ],
        cwd=REPO,
    )
    print(f"wrote {display_path(out)}")


def build_remote_installer(raw_version: str, tag: str, dist: Path) -> None:
    template = (REPO / "packaging" / "linux" / "install-remote.sh.in").read_text(encoding="utf-8")
    script = template.replace("@TAG@", tag).replace("@RAW_VERSION@", raw_version)
    out = dist / f"say-install-{raw_version}.sh"
    out.write_text(script, encoding="utf-8")
    os.chmod(out, 0o755)
    print(f"wrote {display_path(out)}")


def write_checksums(dist: Path) -> None:
    entries = []
    for path in sorted(dist.iterdir()):
        if not path.is_file() or path.name == "SHA256SUMS":
            continue
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        entries.append(f"{digest}  {path.name}\n")
    (dist / "SHA256SUMS").write_text("".join(entries), encoding="utf-8")
    print("wrote dist/SHA256SUMS")


def build_target_binary(target: str, prefix: Path) -> Path:
    run(
        [
            "zig",
            "build",
            f"-Dtarget={target}",
            "-Doptimize=ReleaseSafe",
            "--prefix",
            str(prefix),
        ],
        cwd=REPO,
    )
    exe_name = "say.exe" if "windows" in target else "say"
    exe = prefix / "bin" / exe_name
    if not exe.exists():
        raise SystemExit(f"expected built binary at {exe}")
    return exe


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dist", default=str(REPO / "dist"), help="output directory")
    parser.add_argument("--tag", default="", help="release tag (e.g. v0.1.0-beta)")
    parser.add_argument("--skip-rpm", action="store_true")
    parser.add_argument("--skip-windows-installer", action="store_true")
    args = parser.parse_args()

    version = detect_version()
    tag = args.tag.strip() or f"v{version}-beta"
    raw_version = tag[1:] if tag.startswith("v") else tag
    dist = Path(args.dist).resolve()
    if dist.exists():
        shutil.rmtree(dist)
    dist.mkdir(parents=True)

    license_file = REPO / "LICENSE"
    install_script = REPO / "packaging" / "linux" / "install.sh"

    for platform, zig_target, arch, deb_arch in LINUX_TARGETS:
        prefix = dist / "build" / platform
        binary = build_target_binary(zig_target, prefix)
        build_linux_generic(platform, raw_version, binary, license_file, install_script, dist)
        build_deb(arch, deb_arch, raw_version, binary, license_file, dist)
        build_rpm(arch, raw_version, binary, license_file, dist, args.skip_rpm)
        build_arch_pkg(arch, raw_version, binary, license_file, dist)
        build_apk(arch, raw_version, binary, license_file, dist)

    for platform, zig_target, arch in WINDOWS_TARGETS:
        prefix = dist / "build" / platform
        exe = build_target_binary(zig_target, prefix)
        build_windows_zip(platform, raw_version, exe, license_file, dist)
        build_windows_installer(
            platform,
            raw_version,
            version,
            exe,
            license_file,
            dist,
            args.skip_windows_installer,
        )

    build_remote_installer(raw_version, tag, dist)
    write_checksums(dist)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
