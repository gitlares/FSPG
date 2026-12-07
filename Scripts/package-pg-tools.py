"""Collect, audit and ad-hoc sign a pinned Apple Silicon client toolchain."""
from pathlib import Path
import hashlib
import re
import shutil
import subprocess
import sys
import tempfile

work = Path(sys.argv[1]).resolve()
versions = ("15.20", "16.16", "17.12", "18.7", "19.0")
system = {"/usr/lib/libSystem.B.dylib", "/usr/lib/libz.1.dylib"}
# Reviewed license texts for the pinned source archives. Fail closed on upgrades.
approved_license_hashes = {
    "3d6af92ff8a4c2cdf69afb1cf44edea727922f5cd0cf8b5f72b11cdecac8fdfd",  # PostgreSQL
    "7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a",  # Apache-2.0
    "8b58c446121a109ccf32edc094bba3010a3d85e4ee3702950db55e4d3e87736c",  # lz4 BSD
    "7055266497633c9025b777c78eb7235af13922117480ed5c674677adc381c9d8",  # zstd BSD
    "fab3dd6bdab226f1c08630b1dd917e11fcb4ec5e1e020e2c16f83a0a13863e85",  # Mozilla MPL-2.0
}

def output(*args):
    return subprocess.check_output(args, text=True).strip()

def links(path):
    return [line.strip().split(" (compatibility")[0] for line in output("otool", "-L", path).splitlines()[1:]]

with tempfile.TemporaryDirectory(dir=work) as scratch:
    stage = Path(scratch) / "Contents"
    helpers, resources = stage / "Helpers", stage / "Resources"
    helpers.mkdir(parents=True)
    resources.mkdir()
    linked = set()
    expected_archives = {"libpq.a", "libpgcommon.a", "libpgcommon_shlib.a", "libpgport.a", "libpgfeutils.a",
                         "libcrypto.a", "libssl.a", "liblz4.a", "libzstd.a"}
    for version in versions:
        for tool in ("pg_dump", "psql"):
            source = work / ("pg-" + version) / "static" / tool
            target = helpers / (tool + "-" + version.split(".")[0])
            shutil.copy2(source, target)
            subprocess.run(["strip", "-S", "-x", target], check=True)
            dependencies = set(links(target))
            if dependencies - system:
                sys.exit(f"Unknown dependency or license in {target}: {dependencies - system}")
            # Static archives disappear from otool output. Inspect actual object
            # files in the link map as well as the final dynamic load commands.
            libs = set(re.findall(r"([^/\s]+\.a)(?:\[\d+\])?\(", source.with_suffix(".map").read_text(encoding="latin-1")))
            if libs - expected_archives or not {"libssl.a", "libcrypto.a", "libpq.a"} <= libs:
                sys.exit(f"Unexpected archive set in {source}: {libs}")
            linked.update(libs)
            if output("lipo", "-archs", target) != "arm64" or "minos 14.4" not in output("vtool", "-show-build", target):
                sys.exit(f"Invalid platform: {target}")
            if "cmd LC_RPATH" in output("otool", "-l", target):
                sys.exit(f"Unexpected runtime search path: {target}")
            subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", target], check=True)
            subprocess.run(["codesign", "--verify", "--strict", target], check=True)
    licenses = [("PostgreSQL " + v, work / "src" / ("postgresql-" + v) / "COPYRIGHT") for v in versions]
    for library, name, license_file in [("libcrypto.a","openssl-3.5.10","LICENSE.txt"),
                                       ("liblz4.a","lz4-1.10.0","lib/LICENSE"),
                                       ("libzstd.a","zstd-1.5.7","LICENSE")]:
        if library in linked:
            licenses.append((name, work / "src" / name / license_file))
    licenses.append(("Mozilla CA certificate data (curl CA Extract)", work / "downloads/MPL.txt"))
    with (resources / "ThirdPartyNotices.txt").open("w") as notices:
        for label, source in licenses:
            content = source.read_text()
            if hashlib.sha256(source.read_bytes()).hexdigest() not in approved_license_hashes:
                sys.exit(f"Missing or unapproved license: {source}")
            notices.write(label + "\n\n" + content + "\n\n")
        if "liblz4.a" in linked:
            # xxHash ships its own BSD notice inside the linked source.
            xxhash = work / "src/lz4-1.10.0/lib/xxhash.c"
            header = xxhash.read_bytes().split(b"*/", 1)[0] + b"*/"
            if hashlib.sha256(header).hexdigest() != "73a2eac67d60a41e9671850e48aa5e3087c6781016535c633a434b1c265b970b":
                sys.exit("Review the updated xxHash license")
            notices.write("xxHash (LZ4)\n\n" + header.decode() + "\n")
    shutil.copy2(work / "downloads/cacert.pem", resources / "pg-ca.pem")
    for exe in helpers.iterdir():
        subprocess.run([exe, "--version"], check=True, env={"LC_ALL":"C"})
    destination = work / "Contents"
    if destination.exists():
        shutil.rmtree(destination)
    stage.rename(destination)
