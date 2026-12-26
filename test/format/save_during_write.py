"""Bazel --run_under wrapper: simulate an editor save during publication."""

import os
import runpy
import sys
from pathlib import Path

root = Path(os.environ["BUILD_WORKSPACE_DIRECTORY"])
files = [root / "example.cpp", root / "sub/with space.h"]
originals = {str(path): path.read_bytes() for path in files}
watching = True


def save(event, args):
    global watching
    if not watching or event != "open" or args[0] not in originals:
        return
    # Ignore our own reads. Intervene only after the other edit is visible.
    watching = False
    for name, original in originals.items():
        if name != args[0] and Path(name).read_bytes() != original:
            (root / "editor-save").replace(args[0])
            return
    watching = True


sys.addaudithook(save)
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name="__main__")
