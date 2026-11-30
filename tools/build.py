#!/usr/bin/env python3
"""Build a release into dist/:

    WhyWeTweakin.exe   the app (Windows only: needs the .NET Framework C# compiler that ships with Windows)
    WhyWeTweakin.ps1   the same app as one self-contained script (config embedded)
    WhyWeTweakin-vX.zip, SHA256SUMS.txt

    python tools/build.py                      # build; skips the .exe when there is no compiler (Linux)
    python tools/build.py --require-exe        # fail if the .exe could not be built
    python tools/build.py --tag v0.1.0         # also check the tag matches the version in wwt.ps1 (implies --require-exe)
"""
import hashlib
import os
import pathlib
import re
import subprocess
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
MARKER = "$script:WwtEmbeddedConfig = $null\n"

src = (ROOT / "wwt.ps1").read_text(encoding="ascii")
version = re.search(r"\$script:WwtVersion = '([^']+)'", src).group(1)
if "--tag" in sys.argv:
    tag = sys.argv[sys.argv.index("--tag") + 1]
    if tag.lstrip("v") != version:
        sys.exit(f"Tag {tag} does not match the version in wwt.ps1 ({version}). Bump $script:WwtVersion first.")
if src.count(MARKER) != 1:
    sys.exit("Embedded-config marker not found exactly once in wwt.ps1")

parts = ["$script:WwtEmbeddedConfig = @{\n"]
for name in ("tweaks", "debloat", "apps"):
    text = (ROOT / "config" / f"{name}.json").read_text(encoding="ascii")
    if re.search(r"^'@", text, re.M):
        sys.exit(f"{name}.json has a line starting with '@, which would end the here-string")
    parts.append(f"    {name} = @'\n{text.rstrip()}\n'@\n")
parts.append("}\n")
built = src.replace(MARKER, "".join(parts))

DIST.mkdir(exist_ok=True)
ps1 = DIST / "WhyWeTweakin.ps1"
# CRLF so Windows tools are happy; ASCII so Windows PowerShell 5.1 reads it correctly.
ps1.write_bytes(built.replace("\r\n", "\n").replace("\n", "\r\n").encode("ascii"))

exe = DIST / "WhyWeTweakin.exe"
exe.unlink(missing_ok=True)
windir = os.environ.get("WINDIR", r"C:\Windows")
csc = pathlib.Path(windir) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
if csc.exists():
    num = ".".join((re.findall(r"\d+", version) + ["0"] * 4)[:4])
    info = DIST / "VersionInfo.cs"
    info.write_text(f'[assembly: System.Reflection.AssemblyVersion("{num}")]\n'
                    f'[assembly: System.Reflection.AssemblyFileVersion("{num}")]\n'
                    f'[assembly: System.Reflection.AssemblyInformationalVersion("{version}")]\n')
    launcher = ROOT / "tools" / "launcher"
    subprocess.run([str(csc), "/nologo", "/target:winexe", "/optimize+", f"/out:{exe}",
                    f"/win32icon:{ROOT / 'assets' / 'wwt.ico'}", f"/win32manifest:{launcher / 'app.manifest'}",
                    f"/resource:{ps1},WhyWeTweakin.ps1", "/reference:System.Windows.Forms.dll", "/reference:System.Management.dll",
                    str(launcher / "Launcher.cs"), str(info)], check=True)
    info.unlink()
elif "--tag" in sys.argv or "--require-exe" in sys.argv:
    sys.exit(f"C# compiler not found at {csc}; release builds must run on Windows")
else:
    print("No C# compiler here, so WhyWeTweakin.exe was not built (build on Windows for the .exe).")

files = [p for p in (exe, ps1) if p.exists()]
zpath = DIST / f"WhyWeTweakin-v{version}.zip"
with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
    for p in files:
        z.write(p, f"WhyWeTweakin/{p.name}")
    z.write(ROOT / "README.md", "WhyWeTweakin/README.md")

sums = "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in files + [zpath])
(DIST / "SHA256SUMS.txt").write_text(sums)
print(f"Built v{version}:\n{sums}", end="")
