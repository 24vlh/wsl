"""Build the release ZIP from the files in workspace-assets.manifest."""
import argparse
import hashlib
import io
from pathlib import Path
import stat
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def package(root):
    names = [line for line in (root / "workspace-assets.manifest").read_text(encoding="utf-8").splitlines()
             if line and not line.startswith("#")]
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name in sorted(names):
            path = root / name
            if path.resolve(strict=True) != path or not path.is_file():
                raise ValueError(f"Expected a regular file: {name}")
            # A fixed date, so the same files always give the same ZIP.
            item = zipfile.ZipInfo(name)
            item.create_system = 3
            item.external_attr = (stat.S_IFREG | (0o755 if name.endswith(".sh") else 0o644)) << 16
            archive.writestr(item, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    return buffer.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New ZIP file in an existing folder")
    target = parser.parse_args().output
    content = package(ROOT)
    with target.open("xb") as stream:
        stream.write(content)
    print(f"{hashlib.sha256(content).hexdigest()}  {target.name}")


if __name__ == "__main__":
    main()
