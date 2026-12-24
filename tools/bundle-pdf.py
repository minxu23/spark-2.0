#!/usr/bin/env python3
"""Write the PDF reader of the Web client from an unpacked pdfjs-dist package.

    npm pack pdfjs-dist@6.5.438 && tar xzf pdfjs-dist-6.5.438.tgz
    python3 tools/bundle-pdf.py package

The Web client only takes the text out of a PDF, so pictures, fonts and the viewer stay out.
"""
import base64
import json
from pathlib import Path
import sys

package, web = Path(sys.argv[1]), Path(__file__).resolve().parents[1] / "clients/web"
build = package / "legacy/build"
(web / "pdf.mjs").write_bytes((build / "pdf.min.mjs").read_bytes())
(web / "pdf-worker.mjs").write_bytes((build / "pdf.worker.min.mjs").read_bytes())
# Many Chinese and Japanese files name the tables of their characters instead of carrying them. One file holds them all.
maps = {path.stem: base64.b64encode(path.read_bytes()).decode() for path in sorted((package / "cmaps").glob("*.bcmap"))}
(web / "pdf-maps.json").write_text(json.dumps(dict(
    version=json.loads((package / "package.json").read_text())["version"],
    license=(package / "cmaps/LICENSE").read_text(), maps=maps), indent=0) + "\n")
