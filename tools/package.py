"""Verify Hoshi HUD resources and build a ZIP containing only the add-on."""
import argparse
import hashlib
from pathlib import Path
import posixpath
import re
import struct
import xml.etree.ElementTree as ET
import zipfile
import zlib

ADDON = Path(__file__).resolve().parents[1] / "AllodsPartyHUD"
ALLOWED = {".lua", ".xdb", ".txt", ".bin", ".bsb", ".bev"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify(files):
    roots = {key: ET.parse(path).getroot()
             for key, path in files.items() if path.suffix == ".xdb"}
    desc = roots["AddonDesc.(UIAddon).xdb"]
    require(desc.findtext("Name") == ADDON.name, "Incompatible configuration name")
    require(files["name.txt"].read_bytes().decode("utf-16").strip() == "Hoshi HUD",
            "Wrong display name")
    references = 0
    for name, root in roots.items():
        for element in root.iter():
            ref, _, fragment = element.get("href", "").partition("#")
            # Editor-only sources are not loaded by the game. The compiled .bin
            # assets are checked below. SampleAddonBase is shipped by the client.
            if not ref or element.tag == "sourceFile" or ref == "/Mods/SampleCommon/SampleAddonBase.lua":
                continue
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), ref))
            require(target in files, f"Missing or case-mismatched reference {name} -> {ref}")
            references += 1
            if fragment:
                expected = re.fullmatch(r"xpointer\(/(\w+)\)", fragment)
                require(expected and roots[target].tag == expected[1], f"Wrong root in {name} -> {ref}")
            if element.tag == "binaryFile":
                payload = files[target].read_bytes()
                require(len(payload) == int(root.findtext("binaryFileSize")), f"Size mismatch in {name}")
                if name.startswith("Widgets/Hoshi/"):
                    decoded = zlib.decompress(payload)
                    size = int(root.findtext("width")) * int(root.findtext("height"))
                    require(root.findtext("type") == "DXT5" and len(decoded) == size + 8
                            and struct.unpack_from("<I", decoded, 4)[0] == size, f"Bad DXT5 data in {target}")

    for script in ("Main.lua", "LibDnD.lua", "Encyclopedia.lua"):
        files["Scripts/" + script].read_bytes().decode("cp1251")
    print(f"Checked {len(roots)} XDB files and {references} runtime links.")


def build(output):
    files = {}
    for path in sorted(ADDON.rglob("*"), key=lambda f: f.as_posix()):
        if not path.is_file():
            continue
        key = path.relative_to(ADDON).as_posix()
        require(path.suffix in ALLOWED and not path.is_symlink() and ADDON in path.resolve().parents,
                f"Unexpected file {key}")
        files[key] = path

    verify(files)
    output.parent.mkdir(parents=True, exist_ok=True)
    require(ADDON not in output.resolve().parents, "Use an output path outside the add-on")
    require(output.suffix.lower() == ".zip", "Output must be a ZIP file")
    entries = {ADDON.name + "/" + key: path for key, path in files.items()}
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name, path in entries.items():
            archive.write(path, name)
    with zipfile.ZipFile(output) as archive:
        require(archive.namelist() == list(entries), "Unexpected archive structure")
        for name, path in entries.items():
            require(archive.read(name) == path.read_bytes(), f"Archive mismatch at {name}")
    print(f"Verified {len(entries)} files in {output}")
    print("SHA256", hashlib.sha256(output.read_bytes()).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, default=Path("dist/Hoshi-HUD.zip"))
    build(parser.parse_args().output)
