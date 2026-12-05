"""Build Windows 10/11 portable executables and current-user NSIS installers."""
import argparse
import os
import re
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

WINDOWS = Path(__file__).resolve().parent
PACKAGING = WINDOWS / "packaging"
ARCHES = {"x86": ("386", 0x014C), "x64": ("amd64", 0x8664)}
WINRES = "github.com/tc-hib/go-winres@v0.3.3"


def nsis_compiler():
    found = shutil.which("makensis")
    if found:
        return found
    for key in ("ProgramFiles(x86)", "ProgramFiles"):
        if key in os.environ:
            candidate = Path(os.environ[key]) / "NSIS" / "makensis.exe"
            if candidate.is_file():
                return str(candidate)
    raise SystemExit("Install NSIS 3 and make makensis available to build the installers.")


def check_app(path, machine):
    """Check the COFF Machine, PE subsystem, and embedded resource directory."""
    with path.open("rb") as exe:
        if exe.read(2) != b"MZ":
            raise ValueError(f"Invalid DOS signature in {path}")
        exe.seek(0x3C)
        pe = struct.unpack("<I", exe.read(4))[0]
        exe.seek(pe)
        if exe.read(4) != b"PE\0\0" or struct.unpack("<H", exe.read(2))[0] != machine:
            raise ValueError(f"Incorrect PE architecture in {path}")
        optional = pe + 24
        exe.seek(optional + 68)
        if struct.unpack("<H", exe.read(2))[0] != 2:
            raise ValueError(f"Expected a GUI executable in {path}")
        directories = 96 if machine == 0x014C else 112
        exe.seek(optional + directories + 16)
        if not all(struct.unpack("<II", exe.read(8))):
            raise ValueError(f"Executable has no Windows resources: {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=["all", *ARCHES], default="all")
    parser.add_argument("--version", default="1.0.1", help="Windows release version (default: %(default)s)")
    parser.add_argument("--out", type=Path, default=WINDOWS.parent / "dist" / "windows")
    parser.add_argument("--winres", type=Path, help="Use a local go-winres v0.3.3 binary (offline builds)")
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9]{1,5}(\.[0-9]{1,5}){2}", args.version) or any(
        int(n) > 65535 for n in args.version.split(".")
    ):
        parser.error("Windows versions must contain three integers between 0 and 65535")
    compiler = nsis_compiler()
    arches = list(ARCHES) if args.arch == "all" else [args.arch]
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    # Work on a private copy so build-time .syso files cannot leak into development
    # builds or collide with another architecture build in the same checkout.
    with tempfile.TemporaryDirectory(prefix="pasteback-win-") as temp:
        stage = Path(temp) / "src"
        shutil.copytree(WINDOWS, stage, ignore=shutil.ignore_patterns("packaging", "__pycache__", "*.syso", "*.exe", ".git"))
        resources = Path(temp) / "resources"
        resources.mkdir()
        for name in ["pasteback.ico", "resources.json"]:
            shutil.copy2(PACKAGING / name, resources / name)
        notices = resources / "THIRD-PARTY-NOTICES.txt"
        notice_sources = [PACKAGING / notices.name, WINDOWS / "ocrdata" / "NOTICE.txt", WINDOWS / "ocrdata" / "LICENSE"]
        notices.write_text("\n\n".join(p.read_text(encoding="utf-8").rstrip() for p in notice_sources) + "\n",
                           encoding="utf-8")
        host_env = os.environ.copy()
        for key in ("GOOS", "GOARCH"):
            host_env.pop(key, None)
        winres = [str(args.winres.resolve())] if args.winres else ["go", "run", WINRES]
        subprocess.run([
            *winres, "make", "--in", str(resources / "resources.json"),
            "--arch", ",".join(ARCHES[a][0] for a in arches), "--out", str(stage / "rsrc"),
            "--file-version", args.version + ".0", "--product-version", args.version + ".0",
        ], cwd=stage, env=host_env, check=True)
        for arch in arches:
            goarch, machine = ARCHES[arch]
            (out / arch).mkdir(exist_ok=True)
            # Produce the final artifacts on their destination volume for atomic replacement.
            with tempfile.TemporaryDirectory(dir=out, prefix="building-") as work:
                binary = Path(work) / "PasteBack.exe"
                setup = Path(work) / f"PasteBack-Setup-{arch}.exe"
                subprocess.run(["go", "build", "-mod=readonly", "-trimpath", "-buildvcs=false", "-ldflags",
                                "-s -w -H=windowsgui", "-o", str(binary), "."],
                               cwd=stage, env=dict(host_env, CGO_ENABLED="0", GOOS="windows", GOARCH=goarch), check=True)
                check_app(binary, machine)
                definitions = {"ARCH": arch, "APP_VERSION": args.version, "APP_BINARY": binary,
                               "SETUP_OUTPUT": setup, "ICON_FILE": resources / "pasteback.ico", "NOTICES_FILE": notices}
                prefix = "/" if os.name == "nt" else "-"
                subprocess.run([compiler, prefix + "V2", *[f"{prefix}D{k}={v}" for k, v in definitions.items()],
                                str(PACKAGING / "installer.nsi")], check=True)
                shutil.copyfile(notices, out / arch / notices.name)
                os.replace(binary, out / arch / "PasteBack.exe")
                os.replace(setup, out / setup.name)
                print(f"Built {out / arch / 'PasteBack.exe'} and {out / setup.name}", flush=True)


if __name__ == "__main__":
    main()
