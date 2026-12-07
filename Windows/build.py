"""Build the portable Windows edition without network or third-party dependencies."""
import argparse
import base64
import re
import os
from urllib.parse import urlsplit
import json
from pathlib import Path
import zipfile

HERE = Path(__file__).resolve().parent
RESOURCES = HERE.parent / "Sources" / "LockedInFlight" / "Resources"
NAME = "Locked In Flight.html"


def build(directory, archive=None, filename=NAME, token="", map_page="https://t2m28.github.io/free-adhd-study-flights/"):
    if not filename or Path(filename).name != filename or not filename.endswith(".html"):
        raise ValueError("The output filename must be an HTML filename without directories.")
    token = token.strip()
    if token:
        try:
            if len(token) > 16000 or not re.fullmatch(r"[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", token):
                raise ValueError()
            head, body, signature = token.split(".")
            decode = lambda value: json.loads(base64.urlsafe_b64decode(value + "=" * (-len(value) % 4)))
            claims = decode(body)
            if decode(head).get("alg") != "ES256" or not isinstance(claims, dict) or not claims:
                raise ValueError()
            scope = claims.get("scope")
            if scope is not None and "mapkit_js" not in (scope if isinstance(scope, list) else str(scope).split()):
                raise ValueError()
        except (ValueError, KeyError, TypeError, AttributeError):
            raise ValueError("Provide a public MapKit JS browser token, never a private signing key.") from None
    url = urlsplit(map_page)
    if url.scheme != "https" or not url.netloc or url.username or url.password or url.query or url.fragment:
        raise ValueError("The hosted map page must be an HTTPS URL without credentials, query, or fragment.")

    catalog = json.loads((RESOURCES / "airports.json").read_text(encoding="utf-8"))
    airports = [[p["code"], p["city"], p["name"], p["countryCode"], p["latitude"], p["longitude"], p.get("localCity", "")] for p in catalog]
    parts = {
        "STYLE": (HERE / "style.css").read_text(encoding="utf-8"),
        "ENGINE": (HERE / "engine.js").read_text(encoding="utf-8"),
        "MAP": (HERE / "apple-map.js").read_text(encoding="utf-8"),
        "APP": (HERE / "app.js").read_text(encoding="utf-8"),
        "AIRPORTS": json.dumps(airports, ensure_ascii=True, separators=(",", ":")).replace("<", r"\u003c"),
        "MAP_CONFIG": json.dumps({"token": token.strip(), "page": map_page}, ensure_ascii=True).replace("<", r"\u003c"),
    }
    page = (HERE / "index.template.html").read_text(encoding="utf-8")
    for key, value in parts.items():
        marker = "/*%" + key + "%*/"
        if page.count(marker) != 1:
            raise ValueError(f"Missing template slot {key}")
        page = page.replace(marker, value)
    directory.mkdir(parents=True, exist_ok=True)
    file = directory / filename
    file.write_bytes(page.encode("utf-8"))
    if archive:
        archive.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(archive, "w") as out:
            item = zipfile.ZipInfo(filename, (2026, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            item.create_system = 3
            item.external_attr = 0o100644 << 16
            out.writestr(item, file.read_bytes())
    print(file)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--zip", type=Path)
    parser.add_argument("--filename", default=NAME, help="Use index.html for HTTPS hosting.")
    parser.add_argument("--mapkit-token-file", type=Path, help="File containing a public Apple Maps browser token.")
    parser.add_argument("--map-page", default="https://t2m28.github.io/free-adhd-study-flights/", help="HTTPS host of this app for the Windows launcher map.")
    args = parser.parse_args()
    build(args.output_dir, args.zip, args.filename, args.mapkit_token_file.read_text().strip() if args.mapkit_token_file else os.environ.get("MAPKIT_JS_TOKEN", ""), args.map_page)
