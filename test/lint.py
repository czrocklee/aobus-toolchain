"""Exercise lint tests in an isolated consumer of the rules archive."""

import re
import shlex
import shutil
import sys
import tempfile
from pathlib import Path

from fixture import prepare, workspace

USES_ONLY = """on: push
jobs:
  shared:
    uses: ./.github/workflows/not-in-srcs.yml
"""
WORKFLOW = (
    USES_ONLY
    + """  test:
    runs-on: project-runner
    steps:
      - run: echo $TEST
      - shell: python
        run: print(undefined_name)
"""
)
SHELL = "#!/usr/bin/env bash\necho $1\n"


def exercise(work):
    root, bazel = prepare(
        work,
        "lint",
        sys.argv[1:],
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        "--test_env=RUFF_OUTPUT_FILE=/dev/null",
        "--test_env=SHELLCHECK_OPTS=--exclude=SC2164",
        "--test_env=TAPLO_CONFIG=.taplo.toml",
        compiler="clang",
        merge_output=True,
    )
    shutil.copy("test/format/driver.bzl", root)
    check_selection(work, root, bazel)
    (root / "lib").mkdir()
    check_load_and_shellcheck_srcs(root, bazel)
    shell_tool = root / "shell-tool"
    shell_tool.write_text(f"""#!/bin/sh
for arg do
    case "$arg" in
        -x|--external-sources) echo "unexpected $arg" >&2; exit 1;;
    esac
done
exec {shlex.quote(shutil.which("shellcheck"))} "$@"
""")
    shell_tool.chmod(0o755)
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
    (root / ".taplo.toml").write_text('exclude = ["**/data*.toml"]\n')
    shell_config = root / "shell.rc"
    shell_config.write_text("disable=SC2086\n")
    (root / "docs.jsonc").write_text('{"MD041": false,}\n')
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
            ["example.py", "example.py.in", "example.pyi"],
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
        "taplo": (
            ["data[1].toml", "data%20set.toml", "taplo-schema.json/example.toml"],
            "#:schema ./missing.json\nx=1\n",
            "x = 1\nx = 2\n",
            "conflicting keys",
        ),
        "markdownlint": (
            ["example.md", "example.markdown", ".markdownlintrc/guide.md"],
            "Text.\n",
            "#  Heading\n",
            "MD019",
        ),
    }
    for names, good, _, _ in cases.values():
        for name in names:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(good)
    # Exercise config discovery above a staging directory inside this checkout.
    # Taplo also treats the parent path as a glob.
    dist = Path.cwd() / "dist"
    dist.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dist, prefix="lint[1]") as tmp:
        Path(tmp, "statix.toml").write_text('disabled = ["manual_inherit"]\n')
        home = Path(tmp, "home")
        home.mkdir()
        Path(tmp, ".markdownlintrc").write_text('{"MD041": false}\n')
        (home / ".markdownlintrc").write_text('{"MD019": false}\n')
        env = ["env", f"TMPDIR={tmp}", f"HOME={home}", "markdownlint_MD025=warning"]
        flags = [
            "--test_output=errors",
            f"--sandbox_writable_path={tmp}",
            "--run_under=" + shlex.join(env),
        ]
        bazel("test", *flags, "//:default_docs", error="example.md:1 error MD041")
        doc = root / "example.md"
        doc.write_text("#  First\n\n# Second\n")
        log = bazel("test", *flags, "//:lint_markdownlint", error="error MD019")
        assert "error MD025" in log and "error MD041" not in log, log
        doc.write_text(cases["markdownlint"][1])
        check_workflows(root, bazel, flags)
        check_nix(root, bazel, flags)
        percent = Path(tmp, "lint%20tmp")
        percent.mkdir()
        percent_flags = [
            f"--sandbox_writable_path={percent}",
            "--run_under=" + shlex.join(["env", f"TMPDIR={percent}"]),
            "--test_output=all",
        ]
        paths, good, bad, diagnostic = cases["taplo"]
        for name in paths:
            (root / name).write_text(bad)
            options = percent_flags if "%" in name else flags
            log = bazel("test", *options, "//:lint_taplo", error=diagnostic)
            assert name in log, log
            (root / name).write_text(good)
        log = bazel("test", *percent_flags, "//:lint_taplo")
        assert "data%20set.toml:" not in log, log
        source = root / "data%20set.toml"
        source.write_text("#:schema\nx=1\n")
        log = bazel("test", *percent_flags, "//:lint_taplo")
        assert "data%20set.toml:" in log and "empty schema directive" in log, log
        source.write_text(good)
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
    bazel("test", "//:lint_shellcheck", "//:embedded")
    shell_tool.write_text("#!/bin/sh\necho 'changed shellcheck' >&2\nexit 1\n")
    check_invalidation("shellcheck", "changed shellcheck")
    bazel("test", "--test_output=errors", "//:embedded", error="changed shellcheck")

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


def check_workflows(root, bazel, flags):
    # Only the opt-in test should diagnose the same unquoted variable.
    bazel("test", *flags, "//:lint_actionlint")
    inline = root / ".github/workflows/inline.yml"
    tools = root / "tools"
    tools.mkdir()
    (tools / "actionlint").symlink_to(shutil.which("actionlint"))
    (tools / "shellcheck").write_text("#!/bin/sh\nexit 0\n")
    for workflow in (USES_ONLY, WORKFLOW):
        inline.write_text(workflow)
        log = bazel(
            "test", *flags, "//:embedded_blocked", error="Cannot execute ShellCheck:"
        )
        assert "tools/shellcheck" in log and "Traceback" not in log, log

    inline.write_text(WORKFLOW)
    bazel(
        "test",
        *flags,
        f"--repo_env=PATH={tools}",
        "//:embedded_host",
        error="Missing shellcheck:",
    )
    for target in ("//:embedded", "//:embedded_host"):
        log = bazel(
            "test",
            *flags,
            "--test_env=SHELLCHECK_OPTS=--exclude=SC2086",
            target,
            error="SC2086:info:",
        )
        assert "inline.yml:" in log and inline.read_text() == WORKFLOW, log

    # Reading this undeclared helper would trigger SC2128 on the array.
    helper = root.parent / "helper.sh"
    helper.write_text("HELPER=(one two)\n")
    script = f'source {shlex.quote(str(helper))}; echo "$HELPER"'
    inline.write_text(WORKFLOW.replace("echo $TEST", script))
    bazel("test", *flags, "//:embedded", "//:embedded_host")


def check_nix(root, bazel, flags):
    (root / "example.nix").write_text("x: x\n")
    broken = root / "broken-deadnix"
    for output in ("unexpected diagnostic", '{"file":"example.nix","results":{}}'):
        broken.write_text(f"#!/bin/sh\necho '{output}'\n")
        broken.chmod(0o755)
        log = bazel(
            "test", *flags, "//:invalid_report", error="Invalid deadnix output:"
        )
        assert output in log and "Traceback" not in log, log

    paths = ("lib/other.nix", "lib/.nix")
    for name in paths:
        (root / name).write_text("x: x\n")
    for name in paths:
        check_nix_file(root, bazel, flags, name)
        (root / name).write_text("x: x\n")


def check_nix_file(root, bazel, flags, name):
    source = root / name
    # Both tests depend on the same sources, but only one should fail at a time.
    for tool, other, bad, diagnostic in (
        ("statix", "deadnix", "x: { x = x; }\n", "better written with"),
        ("deadnix", "statix", "x: 1\n", "Unused lambda argument: x"),
    ):
        source.write_text(bad)
        log = bazel("test", "--keep_going", *flags, "//:nix", error=diagnostic)
        assert f"FAIL: //:nix_{tool} " in log, log
        assert re.search(rf"//:nix_{other}\s+PASSED", log), log
        assert re.search(rf"{re.escape(name)}[:>]1:", log), log
        assert source.read_bytes() == bad.encode(), tool

    for content, diagnostic in (
        (b"{ a = ; }\n", "TOKEN_SEMICOLON"),
        (b"# \xe9\nx: x\n", "UTF-8"),
    ):
        source.write_bytes(content)
        log = bazel("test", "--keep_going", *flags, "//:nix", error=diagnostic)
        for tool in ("deadnix", "statix"):
            assert f"FAIL: //:nix_{tool} " in log, log
            output = (root / f"bazel-testlogs/nix_{tool}/test.log").read_text()
            assert name in output and diagnostic in output, output
        assert source.read_bytes() == content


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
    (root / "example.py.in").write_text("not valid Python!\n")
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
    for tool in (
        "actionlint",
        "deadnix",
        "markdownlint",
        "shellcheck",
        "statix",
        "format_buildifier",
        "format_taplo",
    ):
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
