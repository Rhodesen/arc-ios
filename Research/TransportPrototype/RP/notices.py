"""Collect only upstream license texts from the locked iPhone dependency graph."""
import json
from pathlib import Path
import subprocess
import sys

graph = json.loads(subprocess.check_output([
    "cargo","metadata","--locked","--filter-platform","aarch64-apple-ios","--format-version","1"
]))
packages = sorted(graph["packages"], key=lambda pkg:(pkg["name"],pkg["version"]))
with open(sys.argv[1],"wb") as output:
    for pkg in packages:
        name = pkg["name"]
        if name == "arca_rp":
            continue
        folder = Path(pkg["manifest_path"]).parent
        files = sorted(p for p in folder.iterdir() if p.is_file() and
                       p.name.lower().startswith(("license","licence","notice","copying")))
        if not files:
            files = [Path(name+".LICENSE")]
        output.write(f"\n{name} {pkg['version']} ({pkg['license']})\n".encode())
        for f in files:
            output.write(f.read_bytes()+b"\n")
