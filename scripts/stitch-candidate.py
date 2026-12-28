"""Record or verify the exact bundle and dependency bytes used in migration checks."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import subprocess


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def inventory(bundle):
    contents = bundle / "Contents"
    if not (contents / "MacOS/Purlory").is_file():
        raise SystemExit("Missing candidate executable")
    files = {}
    for path in sorted(bundle.rglob("*")):
        if path.is_symlink():
            raise SystemExit("Unexpected bundle symlink")
        if path.is_file():
            files[path.relative_to(bundle).as_posix()] = digest(path)
    plist = contents / "Info.plist"
    info = plistlib.loads(plist.read_bytes()) if plist.exists() else {}
    return {
        "files": files,
        "revision": info.get("PurlorySourceRevision"),
        "dirty": info.get("PurlorySourceDirty", True),
        "packageResolved": digest(Path(__file__).resolve().parents[1] / "Package.resolved"),
        "os": platform.platform(),
        "swift": subprocess.check_output(["swift", "--version"], text=True).strip(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("record", "verify"))
    parser.add_argument("bundle", type=Path)
    parser.add_argument("record", type=Path)
    parser.add_argument("--require-clean", action="store_true")
    args = parser.parse_args()
    record = inventory(args.bundle)
    if args.require_clean and (record["dirty"] or not record["revision"]):
        raise SystemExit("A verified source revision and clean build are required")
    if args.operation == "record":
        with args.record.open("x") as stream:
            json.dump(record, stream, indent=2, sort_keys=True)
            stream.write("\n")
    elif json.loads(args.record.read_bytes()) != record:
        raise SystemExit("Candidate identity mismatch")


if __name__ == "__main__":
    main()
