"""Check the exported compile action for the shared plugin."""

import json
import sys
from itertools import pairwise
from pathlib import Path

(entry,) = json.load(sys.stdin)
args = entry["arguments"]
directory = Path(entry["directory"])
assert entry["file"] == str(Path.cwd() / "Probe.cpp")
assert args[args.index("-c") + 1] == entry["file"]
assert args[args.index("-o") + 1] == entry["output"]
assert "-std=c++26" in args and "-DNDEBUG" in args
abi = directory / args[args.index("-include") + 1]
assert "Plugin RTTI does not match" in abi.read_text(), abi
includes = [directory / path for flag, path in pairwise(args) if flag == "-isystem"]
for header in ["clang-tidy/ClangTidyCheck.h", "llvm/Config/llvm-config.h"]:
    assert any((root / header).is_file() for root in includes), (header, includes)
