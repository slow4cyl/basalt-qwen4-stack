#!/usr/bin/env python3
"""Reconstruct the two published commits in a clean Basalt v0.8.0 checkout, offline."""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

PATCHES = Path(__file__).resolve().parents[1] / "config/patches/p24"
BASE = "bb70ebecd4fa0a0413aceaa42922f36b3fe810b7"
# The original staging identity, time and message are inputs to Git's object hash.
LAYERS = (
    ("production.patch", "6573983c7dbf66ac0fcbcc0c883e22246683a19d82b9b589d2d6e30193fd6399",
     "77041eb5ea6c4bfe8f115d1c0014737e113a4788", "3193bac4b274c02b794860dfda432c7d6c214731",
     1797385933, "Retain local DOSE options and DFlash2 cap and bank stride on Basalt 0.8.0"),
    ("p24.patch", "1c10e4afaceb6eee9d57b75d76f718a949e8673b1e7398f1b7ad1f708ef27673",
     "9ba2f37c5d05ece4d045d86b21754656a9d163f1", "000857369845573143400fa1e2a20fd303ffe68b",
     1797386161, "Port the reviewed P24 experiment over the separate local 0.8.0 customizations"),
)


def prepare(src):
    def git(*args, data=None, index=None):
        env = os.environ.copy()
        if index:
            env["GIT_INDEX_FILE"] = str(index)
        return subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-C", str(src), *args],
                              env=env, input=data, stdout=subprocess.PIPE, check=True).stdout.decode().strip()

    if not (src / ".git").is_dir():
        raise SystemExit("Expected a standalone Basalt clone.")
    head = git("rev-parse", "HEAD")
    if head not in (BASE, LAYERS[-1][3]):
        raise SystemExit(f"Unexpected Basalt HEAD {head}. Use a clean v0.8.0 clone.")
    if git("status", "--porcelain", "--ignored"):
        raise SystemExit("Source has local files or edits. Preserve them and choose a fresh --prefix.")
    # Build the trees off to the side. A bad patch never leaves half-applied files.
    with tempfile.TemporaryDirectory() as tmp:
        index = Path(tmp) / "index"
        parent = BASE
        git("read-tree", parent, index=index)
        for name, digest, tree, commit, epoch, message in LAYERS:
            patch = (PATCHES / name).read_bytes()
            if hashlib.sha256(patch).hexdigest() != digest:
                raise SystemExit(f"{name} SHA-256 mismatch")
            git("apply", "--cached", "--whitespace=nowarn", "-", data=patch, index=index)
            if git("write-tree", index=index) != tree:
                raise SystemExit(f"{name} source tree mismatch")
            who = f"BASALT staging <basalt@localhost> {epoch} -0600"
            obj = f"tree {tree}\nparent {parent}\nauthor {who}\ncommitter {who}\n\n{message}\n"
            parent = git("hash-object", "-w", "-t", "commit", "--stdin", data=obj.encode())
            if parent != commit:
                raise SystemExit(f"{name} commit mismatch")
            print(f"Verified {name}  {commit}  tree {tree}")
    if head != parent:
        git("checkout", "--quiet", "--detach", parent)
    if git("rev-parse", "HEAD") != parent or git("status", "--porcelain", "--ignored"):
        raise SystemExit("Final source check failed")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("src", type=Path, help="clean, dedicated checkout of Basalt v0.8.0")
    try:
        prepare(cli.parse_args().src.resolve())
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
