#!/usr/bin/env python3
"""Render the FSPG artwork into the macOS AppIcon asset catalog."""
import json
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
catalog = root / "SequelPGApp/Resources/Assets.xcassets/AppIcon.appiconset"
source = root / "docs/branding/FSPG.svg"
images = json.loads((catalog / "Contents.json").read_text())["images"]

with tempfile.TemporaryDirectory() as directory:
    master = Path(directory) / "master.png"
    subprocess.run(["sips", "-s", "format", "png", source, "--out", master], check=True)
    for image in images:
        points = int(image["size"].split("x")[0])
        pixels = str(points * int(image["scale"].removesuffix("x")))
        subprocess.run(["sips", "-z", pixels, pixels, master,
                        "--out", catalog / image["filename"]], check=True)
