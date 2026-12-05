"""Publish a self-contained Windows WPF release app, its notices and its installer."""
import argparse
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

WPF = Path(__file__).resolve().parents[1]
ROOT = WPF.parent
PROJECT = WPF / "PasteBack.csproj"
PACKAGING = ROOT / "Windows" / "packaging"
ARCHES = {"x64": 0x8664, "x86": 0x014C}


def nsis():
    executable = shutil.which("makensis")
    if executable:
        return executable
    for key in ("ProgramFiles(x86)", "ProgramFiles"):
        if key in os.environ:
            exe = Path(os.environ[key]) / "NSIS" / "makensis.exe"
            if exe.is_file():
                return str(exe)
    raise RuntimeError("Install NSIS 3 before building the installer.")


def package_notices(folder, *, require_third_party):
    # Case varies across packages (e.g. LICENSE in WindowsDesktop, LICENSE.TXT in CoreCLR).
    files = {f.name.lower(): f for f in folder.iterdir() if f.is_file()}
    license_file = files.get("license.txt") or files.get("license")
    notices_file = files.get("third-party-notices.txt")
    if not license_file or (require_third_party and not notices_file):
        raise ValueError(f"Missing license or required third-party notices in {folder}")
    result = []
    for file in (license_file, notices_file):
        if file:
            contents = file.read_text(encoding="utf-8-sig").strip()
            if not contents:
                raise ValueError(f"Empty license: {file}")
            result.append(contents)
    return result


def notices_for_build(msbuild, arch):
    query = subprocess.check_output([
        *msbuild, "-t:ResolveFrameworkReferences", "-getItem:ResolvedRuntimePack",
        "-getProperty:ProjectAssetsFile,Version",
    ], text=True, encoding="utf-8-sig")
    metadata = json.loads(query)
    version = metadata["Properties"]["Version"]
    data = ["PasteBack for Windows — third-party notices"]
    core = f"Microsoft.NETCore.App.Runtime.win-{arch}"
    desktop = f"Microsoft.WindowsDesktop.App.Runtime.win-{arch}"
    packs = {p["NuGetPackageId"].lower(): p for p in metadata["Items"]["ResolvedRuntimePack"]}
    for name in (core, desktop):
        pack = packs[name.lower()]
        data.append(f"{name} {pack['NuGetPackageVersion']}")
        data.extend(package_notices(Path(pack["PackageDirectory"]), require_third_party=name == core))

    assets = json.loads(Path(metadata["Properties"]["ProjectAssetsFile"]).read_text(encoding="utf-8-sig"))
    for name in ("SkiaSharp", "SkiaSharp.NativeAssets.Win32"):
        key, entry = next((k, e) for k, e in assets["libraries"].items() if k.split("/")[0].lower() == name.lower())
        folder = next(path for root in assets["packageFolders"] if (path := Path(root) / entry["path"]).is_dir())
        data.append(key)
        data.extend(package_notices(folder, require_third_party=name.endswith(".Win32")))

    # The original installer notices include the full NSIS and compression-module license texts.
    all_notices = (PACKAGING / "THIRD-PARTY-NOTICES.txt").read_text(encoding="utf-8")
    marker = "NSIS installer runtime\n"
    data.append(all_notices[all_notices.index(marker):].rstrip())
    return version, "\n\n".join(data) + "\n"


def verify_architecture(exe, arch):
    with exe.open("rb") as f:
        if f.read(2) != b"MZ":
            raise ValueError(f"Invalid executable {exe}")
        f.seek(60)
        f.seek(struct.unpack("<I", f.read(4))[0])
        if f.read(4) != b"PE\0\0" or struct.unpack("<H", f.read(2))[0] != ARCHES[arch]:
            raise ValueError(f"Unexpected PE architecture for {arch}: {exe}")


def build(arch, output, compiler):
    rid = "win-" + arch
    options = [f"-p:RuntimeIdentifier={rid}", "-p:Configuration=Release",
               "-p:SelfContained=true", "-p:PublishSingleFile=true", "-p:EnableWindowsTargeting=true"]
    with tempfile.TemporaryDirectory(dir=output, prefix=".building-") as folder:
        temp = Path(folder)
        publish = temp / "publish"
        subprocess.run(["dotnet", "publish", str(PROJECT), *options, "-p:DebugType=None",
                        "-p:DebugSymbols=false", "-o", str(publish)], check=True)
        app = publish / "PasteBack.exe"
        verify_architecture(app, arch)
        # Only the executable and notices ship. Fail if publication gains a required sidecar.
        for file in publish.rglob("*"):
            if file.is_file() and file != app and file.suffix.lower() != ".pdb" and file.name.lower() not in {
                    "license", "license.txt", "third-party-notices.txt"}:
                raise ValueError(f"Unexpected single-file publish output: {file.relative_to(publish)}")
        version, notices = notices_for_build(["dotnet", "msbuild", str(PROJECT), *options, "-nologo"], arch)
        if os.environ.get("GITHUB_REF_TYPE") == "tag" and os.environ["GITHUB_REF_NAME"] != "windows-v" + version:
            raise ValueError(f"Windows release tag must match project version {version}")
        notice_file = temp / "THIRD-PARTY-NOTICES.txt"
        notice_file.write_text(notices, encoding="utf-8")
        setup = temp / f"PasteBack-Setup-{arch}.exe"
        defs = {"ARCH": arch, "APP_VERSION": version, "APP_BINARY": app, "SETUP_OUTPUT": setup,
                "ICON_FILE": PACKAGING / "pasteback.ico", "NOTICES_FILE": notice_file}
        switch = "/" if os.name == "nt" else "-"
        subprocess.run([compiler, switch + "V2", *(f"{switch}D{k}={v}" for k, v in defs.items()),
                        str(PACKAGING / "installer.nsi")], check=True)
        directory = output / arch
        directory.mkdir(exist_ok=True)
        os.replace(app, directory / app.name)
        os.replace(notice_file, directory / notice_file.name)
        os.replace(setup, output / setup.name)
        print(f"Built PasteBack {version} for {rid}: {output / setup.name}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=["all", *ARCHES], default="all")
    parser.add_argument("--out", type=Path, default=ROOT / "dist" / "windows-wpf")
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    compiler = nsis()
    for arch in (ARCHES if args.arch == "all" else [args.arch]):
        build(arch, out, compiler)
