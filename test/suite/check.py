import os
import subprocess
import sys
from pathlib import Path

if not sys.flags.isolated:
    sys.exit("Expected isolated Python")

app, sample = map(Path, sys.argv[1:])
result = subprocess.run(
    [app.absolute()],
    input=sample.read_text(),
    text=True,
    capture_output=True,
    cwd=os.environ["TEST_TMPDIR"],
    check=True,
)
if result.stdout != "14\n":
    sys.exit(f"Unexpected score: {result.stdout!r}")
print("Integration passed: score is 14")
