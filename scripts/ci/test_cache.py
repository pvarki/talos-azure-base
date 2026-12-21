"""Test with uv run --no-project --python 3.14 python scripts/ci/test_cache.py."""

import hashlib
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest

from cache import convert


def archive(arch="amd64", corrupt=False, missing=False, config_arch=None):
    files = {}

    def blob(data):
        content = json.dumps(data).encode()
        digest = hashlib.sha256(content).hexdigest()
        files[f"images/blobs/sha256/{digest}"] = content
        return {"digest": f"sha256:{digest}", "size": len(content)}

    config = blob({"os": "linux", "architecture": config_arch or arch})
    layer = blob("data")
    key = "images/blobs/sha256/" + layer["digest"][7:]
    if corrupt:
        files[key] = b'"fake"'
    if missing:
        del files[key]
    child = blob({"config": config, "layers": [layer]})
    child["platform"] = {"os": "linux", "architecture": arch}
    other = "arm64" if arch == "amd64" else "amd64"
    index = blob(
        {"manifests": [child, {"platform": {"os": "linux", "architecture": other}}]}
    )
    ref = "ghcr.io/pvarki/test:v1@" + index["digest"]
    index["annotations"] = {"org.opencontainers.image.ref.name": ref}
    files["images/index.json"] = json.dumps({"manifests": [index]}).encode()
    files["zarf.yaml"] = json.dumps(
        {
            "metadata": {
                "name": "opendefence-cloud",
                "version": "1",
                "architecture": arch,
            },
            "components": [{"images": [ref]}],
        }
    ).encode()
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:zst") as tar:
        for name, body in files.items():
            entry = tarfile.TarInfo(name)
            entry.size = len(body)
            tar.addfile(entry, io.BytesIO(body))
    data.seek(0)
    return data


class CacheTest(unittest.TestCase):
    def test_pinned_index(self):
        with tempfile.TemporaryDirectory() as output:
            convert(archive(), output, "1")
            cache = Path(output) / "cache"
            repo = cache / "manifests/ghcr.io/pvarki/test"
            self.assertIn("manifests", json.loads((repo / "reference/v1").read_bytes()))
            self.assertEqual(len(list((repo / "digest").iterdir())), 2)
            self.assertEqual(len(list((cache / "blob").iterdir())), 2)

    def test_arm64(self):
        with tempfile.TemporaryDirectory() as output:
            convert(archive("arm64"), output, "1", "arm64")
        with tempfile.TemporaryDirectory() as output, self.assertRaises(ValueError):
            convert(archive("arm64", config_arch="amd64"), output, "1", "arm64")

    def test_invalid_images(self):
        for data in (archive("arm64"), archive(corrupt=True), archive(missing=True)):
            with tempfile.TemporaryDirectory() as output:
                with self.assertRaises((ValueError, FileNotFoundError)):
                    convert(data, output, "1")


if __name__ == "__main__":
    unittest.main()
