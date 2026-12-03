#!/usr/bin/env python3
"""Exercise interrupted RePKG writes in disposable output directories."""
import json
import random
import resource
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
from make_test_pkg import build_pkg, build_tex


def limit_output_file_size():
    # The synthetic conversion and raw output exceed this limit.
    resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))


def extract(engine, source, destination, *options, limit=False):
    return subprocess.run(
        [engine, "extract", source, "-o", destination, *options],
        preexec_fn=limit_output_file_size if limit else None,
        capture_output=True,
        timeout=30,
    )


def require_success(result):
    assert result.returncode == 0 and b"Done" in result.stdout.splitlines(), result


def verify_conversion(engine, root):
    random_source = random.Random(42)
    pixels = bytes(random_source.getrandbits(8) for _ in range(64 * 64 * 4))
    texture = build_tex(64, 64)[:-len(pixels)] + pixels
    package = root / "texture.pkg"
    package.write_bytes(build_pkg([("noise.tex", texture)]))
    destination = root / "conversion"
    destination.mkdir()
    # Preserve the raw file so the limit hits the converted PNG write.
    (destination / "noise.tex").write_bytes(texture)
    image = destination / "noise.png"
    result = extract(engine, package, destination, limit=True)
    assert result.returncode != 0, result
    assert not image.exists(), f"interrupted conversion published {image.stat().st_size} bytes"
    require_success(extract(engine, package, destination))
    assert image.read_bytes().startswith(b"\x89PNG\r\n\x1a\n") and image.stat().st_size > 512


def verify_raw_overwrite(engine, root):
    package = root / "raw.pkg"
    data = b"synthetic raw entry\n" * 100
    package.write_bytes(build_pkg([("entry.txt", data)]))
    destination = root / "raw"
    destination.mkdir()
    existing = destination / "entry.txt"
    existing.write_bytes(b"existing output")
    result = extract(engine, package, destination, "--overwrite", limit=True)
    assert result.returncode != 0, result
    assert existing.read_bytes() == b"existing output", "interrupted overwrite changed the existing file"
    require_success(extract(engine, package, destination, "--overwrite"))
    assert existing.read_bytes() == data


def verify_project_copy(engine, root):
    source = root / "sidecar-source"
    source.mkdir()
    package = source / "scene.pkg"
    package.write_bytes(build_pkg([("scene.json", b"{}")]))
    project = json.dumps({"title": "Atomic fixture", "preview": "preview.jpg"}).encode()
    preview = b"synthetic preview bytes\n" * 200
    (source / "project.json").write_bytes(project)
    (source / "preview.jpg").write_bytes(preview)

    destination = root / "sidecars"
    destination.mkdir()
    blocked_preview = destination / "preview.jpg"
    blocked_preview.mkdir()
    marker = blocked_preview / "existing.txt"
    marker.write_bytes(b"existing directory")
    result = extract(engine, package, destination, "-c")
    assert result.returncode != 0, result
    assert marker.read_bytes() == b"existing directory"
    marker.unlink()
    blocked_preview.rmdir()

    require_success(extract(engine, package, destination, "-c"))
    assert blocked_preview.read_bytes() == preview
    output_project = destination / "project.json"
    assert output_project.read_bytes() == project

    output_project.write_bytes(b"existing project")
    blocked_preview.write_bytes(b"existing preview")
    require_success(extract(engine, package, destination, "-c"))
    assert output_project.read_bytes() == b"existing project"
    assert blocked_preview.read_bytes() == b"existing preview"
    require_success(extract(engine, package, destination, "-c", "--overwrite"))
    assert output_project.read_bytes() == project
    assert blocked_preview.read_bytes() == preview


def main():
    engine = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="pkd-atomic-outputs-") as temporary:
        root = Path(temporary)
        verify_conversion(engine, root)
        print("  PASS interrupted conversion and retry")
        verify_raw_overwrite(engine, root)
        print("  PASS interrupted raw overwrite")
        verify_project_copy(engine, root)
        print("  PASS project and preview copy policies")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify_atomic_outputs.py <repkg executable>")
    main()
