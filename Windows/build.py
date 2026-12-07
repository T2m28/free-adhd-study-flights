"""Build the portable Windows edition without network or third-party dependencies."""
import argparse
import base64
import json
from pathlib import Path
import zipfile

HERE = Path(__file__).resolve().parent
RESOURCES = HERE.parent / "Sources" / "LockedInFlight" / "Resources"
NAME = "Locked In Flight.html"


def build(directory, archive=None):
    catalog = json.loads((RESOURCES / "airports.json").read_text(encoding="utf-8"))
    airports = [[p["code"], p["city"], p["name"], p["countryCode"], p["latitude"], p["longitude"], p.get("localCity", "")] for p in catalog]
    parts = {
        "STYLE": (HERE / "style.css").read_text(encoding="utf-8"),
        "ENGINE": (HERE / "engine.js").read_text(encoding="utf-8"),
        "GLOBE": (HERE / "globe.js").read_text(encoding="utf-8"),
        "APP": (HERE / "app.js").read_text(encoding="utf-8"),
        "AIRPORTS": json.dumps(airports, ensure_ascii=True, separators=(",", ":")).replace("<", r"\u003c"),
        "EARTH": base64.b64encode((RESOURCES / "Earth.jpg").read_bytes()).decode("ascii"),
    }
    page = (HERE / "index.template.html").read_text(encoding="utf-8")
    for key, value in parts.items():
        marker = "/*%" + key + "%*/"
        if page.count(marker) != 1:
            raise ValueError(f"Missing template slot {key}")
        page = page.replace(marker, value)
    directory.mkdir(parents=True, exist_ok=True)
    file = directory / NAME
    file.write_bytes(page.encode("utf-8"))
    if archive:
        archive.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(archive, "w") as out:
            item = zipfile.ZipInfo(NAME, (2026, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            item.create_system = 3
            item.external_attr = 0o100644 << 16
            out.writestr(item, file.read_bytes())
    print(file)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--zip", type=Path)
    args = parser.parse_args()
    build(args.output_dir, args.zip)
