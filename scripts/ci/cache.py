"""Convert the verified Zarf archive on stdin into Talos' flat image cache."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def convert(source, output, version, arch="amd64"):
    output = Path(output)
    cache = output / "cache"
    (cache / "blob").mkdir(parents=True)
    metadata = {}
    with tempfile.TemporaryDirectory(dir=output) as temp:
        # Never extract archive paths. Store only digest-named regular files.
        with tarfile.open(fileobj=source, mode="r|zst", bufsize=2**20) as archive:
            for member in archive:
                if not member.isfile():
                    continue
                name = member.name
                if name in ("zarf.yaml", "images/index.json"):
                    require(name not in metadata and member.size < 16 * 1024**2, name)
                    metadata[name] = archive.extractfile(member).read()
                elif re.fullmatch(r"images/blobs/sha256/[0-9a-f]{64}", name):
                    with (Path(temp) / Path(name).name).open("xb") as f:
                        shutil.copyfileobj(archive.extractfile(member), f, 2**20)

        definition = json.loads(
            subprocess.check_output(
                [
                    "yq",
                    "-o=json",
                    '{"metadata": .metadata, "images": [.components[].images[]]}',
                    "-",
                ],
                input=metadata["zarf.yaml"],
            )
        )
        meta = definition["metadata"]
        require(
            (meta["name"], meta["architecture"], meta["version"])
            == ("opendefence-cloud", arch, version),
            "Wrong package",
        )
        refs = {
            ref
            for ref in definition["images"]
            if not re.search(r":sha256-[0-9a-f]{64}\.(sig|att)$", ref)
        }
        require(refs, "No workload images")

        verified = set()

        def blob(desc):
            digest = desc["digest"]
            require(re.fullmatch(r"sha256:[0-9a-f]{64}", digest), digest)
            path = Path(temp) / digest[7:]
            require(path.stat().st_size == desc["size"], digest)
            if digest not in verified:
                with path.open("rb") as f:
                    require(
                        hashlib.file_digest(f, "sha256").hexdigest() == digest[7:],
                        digest,
                    )
                verified.add(digest)
            return path

        def link(desc, dest):
            path = blob(desc)
            if dest.exists():
                require(path.samefile(dest), f"Conflicting cache entry {dest}")
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                os.link(path, dest)

        def manifest(desc, repo):
            link(desc, repo / "digest" / desc["digest"].replace(":", "-"))
            data = json.loads(blob(desc).read_bytes())
            if "manifests" in data:
                children = [
                    child
                    for child in data["manifests"]
                    if child.get("platform", {}).get("os") == "linux"
                    and child["platform"].get("architecture") == arch
                ]
                require(len(children) == 1, f"Expected one linux/{arch} child in {repo}")
                manifest(children[0], repo)
                return
            config = json.loads(blob(data["config"]).read_bytes())
            require(
                (config["os"], config["architecture"]) == ("linux", arch), str(repo)
            )
            for item in [data["config"], *data["layers"]]:
                link(item, cache / "blob" / item["digest"].replace(":", "-"))

        found = set()
        for desc in json.loads(metadata["images/index.json"])["manifests"]:
            ref = desc.get("annotations", {}).get("org.opencontainers.image.ref.name")
            if ref not in refs:
                continue
            match = re.fullmatch(
                r"([a-z0-9.-]+(?::[0-9]+)?)/([a-z0-9._/-]+)(?::([a-zA-Z0-9_][a-zA-Z0-9._-]*))?"
                r"(?:@(sha256:[0-9a-f]{64}))?",
                ref,
            )
            require(match and ref not in found, ref)
            host, name, tag, digest = match.groups()
            require(
                all(p not in ("", ".", "..") for p in [host, *name.split("/")]), ref
            )
            require((tag or digest) and (not digest or desc["digest"] == digest), ref)
            repo = cache / "manifests" / re.sub(r":([0-9]+)$", r"_\1_", host) / name
            manifest(desc, repo)
            if tag:
                link(desc, repo / "reference" / tag)
            found.add(ref)
        require(found == refs, f"Missing images: {refs - found}")
        (output / "images.json").write_text(json.dumps(sorted(found)))
        print(f"Verified {len(found)} workload images and {len(verified)} OCI objects")


if __name__ == "__main__":
    convert(sys.stdin.buffer, Path(sys.argv[1]), sys.argv[2], os.environ.get("ARCH", "amd64"))
