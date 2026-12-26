"""Exercise a rules upgrade and rollback without changing the consumer or output base."""

import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

from suite import check_results, prepare_suite


def contents(archive):
    with tarfile.open(archive, "r:gz") as tar:
        return {m.name: tar.extractfile(m).read() for m in tar if m.isfile()}


def check_selection(root, expected, names):
    # Follow the test's actual launcher, not a guessed canonical repository name.
    launcher = (root / "bazel-bin/integration").resolve(strict=True)
    repo = next(path for path in launcher.parents if (path / "MODULE.bazel").is_file())
    for name in sorted(names):
        assert not Path(name).is_absolute() and ".." not in Path(name).parts, name
        path = repo / name
        actual = path.read_bytes() if path.is_file() else None
        assert actual == expected.get(name), f"Unexpected rules input: {name}"


def exercise(work, old, new):
    root, bazel = prepare_suite(work, "gcc", old)
    staging = work / "candidate"
    staging.mkdir()
    candidate, _ = prepare_suite(staging, "gcc", new)
    before = contents(work / "rules.tar.gz")
    after = contents(staging / "rules.tar.gz")
    if before == after:
        sys.exit("The two archives must contain different rules files")

    module = root / "MODULE.bazel"
    original = module.read_bytes()
    upgrade = (candidate / "MODULE.bazel").read_bytes()
    lock = root / "MODULE.bazel.lock"
    locked = lock.read_bytes()
    logs = root / "bazel-testlogs"
    for step, pin, expected in [
        ("baseline", original, before),
        ("upgrade", upgrade, after),
        ("rollback", original, before),
    ]:
        module.write_bytes(pin)
        for test in ["unit", "integration"]:
            (logs / test / "test.xml").unlink(missing_ok=True)
        bazel("test", "--nocache_test_results", "//:unit", "//:integration", "//:app")
        assert lock.read_bytes() == locked
        check_results(logs)
        check_selection(root, expected, before.keys() | after.keys())
        installed = work / "installed" / step
        installed.mkdir(parents=True)
        app = shutil.copy(root / "bazel-bin/app", installed)
        output = subprocess.check_output(
            [app], cwd=installed, env={}, input="51\n", text=True
        )
        assert output == "100\n", output
        print(f"Passed: {step}, rules, tests and installed app.", flush=True)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the upgrade test with Python assertions enabled")
    if len(sys.argv) != 5:
        sys.exit("Usage: python3 test/upgrade.py OLD OLD_SHA256 NEW NEW_SHA256")
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory), sys.argv[1:3], sys.argv[3:])
