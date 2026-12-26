"""Exercise lint tests in an isolated consumer of the rules archive."""

import re
import shlex
import shutil
import sys
import tempfile
from pathlib import Path

from fixture import prepare, workspace

WORKFLOW = """on: push
jobs:
  shared:
    uses: ./.github/workflows/not-in-srcs.yml
  test:
    runs-on: project-runner
    steps:
      - run: echo $TEST
      - shell: python
        run: print(undefined_name)
"""
SHELL = "#!/usr/bin/env bash\necho $1\n"


def exercise(work):
    root, bazel = prepare(
        work,
        "lint",
        sys.argv[1:],
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        "--test_env=RUFF_OUTPUT_FILE=/dev/null",
        "--test_env=SHELLCHECK_OPTS=--exclude=SC2164",
        compiler="clang",
        merge_output=True,
    )
    shutil.copy("test/format/driver.bzl", root)
    check_selection(work, root, bazel)
    (root / "lib").mkdir()
    check_load_and_shellcheck_srcs(root, bazel)
    shell_tool = root / "shell-tool"
    shell_tool.symlink_to(shutil.which("shellcheck"))
    (root / "lib/caller.sh").write_text("#!/bin/bash\n. ./helper\n")
    command = root / "command.py"
    command.write_text("#!/usr/bin/env python3\nprint(42)\n")
    command.chmod(0o755)
    (root / "imports.toml").write_text("""fix = true
fix-only = true
force-exclude = true
exclude = ["example.py", "example.pyi"]
[lint]
select = ["I001", "EXE001"]
""")
    shell_config = root / "shell.rc"
    shell_config.write_text("disable=SC2086\n")
    (root / "warnings.json").write_text('{"warnings": "-module-docstring"}\n')
    (root / "runners.yaml").write_text(
        "self-hosted-runner:\n  labels: [project-runner]\n"
        "paths:\n  .github/workflows/except.yml:\n    ignore: ['.*']\n"
    )
    for name in (
        "ignored.txt",
        "docs/.github/workflows/ignored.yaml",
        ".github/workflows/nested/ignored.yml",
    ):
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("invalid: [\n")

    (root / ".github/workflows/except.yml").write_text(
        WORKFLOW.replace("project-runner", "unknown-runner")
    )
    cases = {
        "ruff": (
            ["example.py", "example.pyi"],
            "import os\nimport sys\n",
            "import sys\nimport os\n",
            "I001",
        ),
        "shellcheck": (
            ["example.sh", "example.bash", "example.bats", "lib/helper"],
            SHELL,
            SHELL + "cd /tmp\n",
            "SC2164",
        ),
        "buildifier": (
            ["BUILD", "WORKSPACE", "example.bazel", "example.bzl"],
            'filegroup( name = "x" )\n',
            'load(":foo.bzl", "foo")\n',
            'example.bzl:1: load: Loaded symbol "foo" is unused',
        ),
        "actionlint": (
            [".github/workflows/check.yml", ".github/workflows/check.yaml"],
            WORKFLOW,
            WORKFLOW.replace("project-runner", "bad-runner"),
            "[runner-label]",
        ),
    }
    for names, good, _, _ in cases.values():
        for name in names:
            (root / name).write_text(good)
    # A temp directory under this checkout must not make Actionlint resolve
    # the consumer's workflow calls against this repository's .github/.
    dist = Path.cwd() / "dist"
    dist.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dist) as tmp:
        bazel(
            "test",
            "//:lint_actionlint",
            "--test_output=errors",
            f"--sandbox_writable_path={tmp}",
            "--run_under=" + shlex.join(["env", f"TMPDIR={tmp}"]),
        )
    bazel("test", "--test_output=errors", "//:lint")

    def check_invalidation(tool, diagnostic):
        log = bazel(
            "test", "--keep_going", "--test_output=errors", "//:lint", error=diagnostic
        )
        assert f"FAIL: //:lint_{tool} " in log, log
        cached = re.findall(r"//:lint_(\w+)\s+\(cached\) PASSED", log)
        assert set(cached) == cases.keys() - {tool}, log
        return log

    for tool, (names, good, bad, diagnostic) in cases.items():
        for name in names:
            assert (root / name).read_bytes() == good.encode(), name
            (root / name).write_text(bad)
        log = check_invalidation(tool, diagnostic)
        for name in names:
            assert f"{name}:" in log or f"{name} line " in log, log
            assert (root / name).read_bytes() == bad.encode(), name
            (root / name).write_text(good)
        if tool == "buildifier":
            assert "WARNINGS.md#load" in log and '"warnings":' not in log, log
            (root / "example.bzl").write_text("x = ]\n")
            log = check_invalidation(tool, "syntax error")
            assert "example.bzl:1:" in log, log
            (root / "example.bzl").write_text(good)
        bazel("test", "--test_output=errors", f"//:lint_{tool}")

    shell_config.write_text("")
    check_invalidation("shellcheck", "SC2086")
    shell_config.write_text("disable=SC2086\n")
    bazel("test", "//:lint_shellcheck")
    shell_tool.unlink()
    shell_tool.write_text("#!/bin/sh\necho 'changed shellcheck' >&2\nexit 1\n")
    shell_tool.chmod(0o755)
    check_invalidation("shellcheck", "changed shellcheck")

    # The configured path controls file type as well as diagnostic locations.
    (root / "warnings.json").write_text('{"path": "virtual/BUILD.bazel"}\n')
    bazel("test", "--test_output=errors", "//:lint_buildifier")
    (root / "example.bzl").write_text('load(":foo.bzl", "foo")\n')
    bazel(
        "test",
        "--test_output=errors",
        "//:lint_buildifier",
        error='virtual/BUILD.bazel:1: load: Loaded symbol "foo" is unused',
    )
    print("Passed: lint diagnostics, source scope, configs and per-tool caching.")


def check_load_and_shellcheck_srcs(root, bazel):
    for package in ("api", "client"):
        (root / package).mkdir()
        (root / package / "BUILD.bazel").write_text('exports_files(glob(["*.bzl"]))\n')
    (root / "api/defs.bzl").write_text('''"""API."""

def old():
    """Old entry point.

    Deprecated:
      Use new instead.
    """
    pass
''')
    (root / "client/use.bzl").write_text('''"""Client."""

load("//api:defs.bzl", "old")

old()
''')
    # Sort the caller into a second batch, separate from its loaded definition.
    for index in range(100):
        (root / f"batch_{index}.bzl").write_text('"""Batch input."""\n')
    counter = root / "count-buildifier"
    counter.write_text(
        "#!/bin/sh\necho 'Buildifier batch' >&2\n"
        f'exec {shlex.quote(shutil.which("buildifier"))} "$@"\n'
    )
    counter.chmod(0o755)
    (root / "lib/helper").write_text(SHELL)
    log = bazel(
        "test",
        "--keep_going",
        "--test_output=errors",
        "//:selected",
        error="deprecated-function",
    )
    assert log.count("Buildifier batch") == 2, log
    assert "FAIL: //:selected_buildifier " in log and "client/use.bzl:" in log, log
    assert "FAIL: //:selected_shellcheck " in log and "SC2086" in log, log


def check_selection(work, root, bazel):
    (root / "example.py").write_text("x = 1\n")
    (root / "ignored.yaml").write_text("invalid: [\n")
    tools = work / "tools"
    tools.mkdir()
    path = f"--repo_env=PATH={tools}"
    override = root / "custom-ruff"
    override.write_text(
        "#!/bin/sh\nset -eu\necho changed > example.py\n"
        "echo 'custom ruff ran' >&2\nexit 1\n"
    )
    override.chmod(0o755)
    bazel("test", path, "--test_output=errors", "//:custom", error="custom ruff ran")
    assert (root / "example.py").read_text() == "x = 1\n"
    repos = work / "base/external"
    assert not list(repos.glob("*+format_ruff"))
    bazel("test", path, "//:python_only", error="Missing ruff:")
    (tools / "ruff").symlink_to(shutil.which("ruff"))
    bazel("test", path, "//:python_only")
    for tool in ("actionlint", "shellcheck", "format_buildifier"):
        assert not list(repos.glob(f"*+{tool}")), tool
    bazel("test", path, "//:unmatched")
    for name in ("foo", "lint-foo", "lint_foo"):
        (tools / name).symlink_to(override)
    log = bazel(
        "cquery",
        path,
        "--output=files",
        "set(@format_lint_foo//:tool @lint_foo//:tool @custom//:tool)",
    )
    assert log.count("/lint-foo\n") == 2 and "/lint_foo\n" in log, log
    print("Passed: custom and standalone Ruff, missing and unmatched linters.")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the lint tests with Python assertions enabled")
    with workspace() as work:
        exercise(work)
