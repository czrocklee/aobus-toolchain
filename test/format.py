"""Exercise formatting in an isolated consumer of the rules archive."""

import shlex
import shutil
import sys
import tempfile
from pathlib import Path

from fixture import prepare


def exercise(work):
    root, bazel = prepare(
        work,
        "format",
        sys.argv[1:],
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        compiler="clang",
        merge_output=True,
    )
    shutil.copy("test/format/driver.bzl", root)
    (root / ".clang-format").write_text(
        "BasedOnStyle: LLVM\nPointerAlignment: Middle\n"
    )
    (root / "project.yaml").write_text("BasedOnStyle: LLVM\nPointerAlignment: Left\n")
    source = root / "example.cpp"
    formatted = source.read_bytes()
    original = b"int*value;\n"
    source.write_bytes(original)
    header = root / "sub" / "with space.h"
    header.parent.mkdir()
    header.write_bytes(original)
    unlisted = root / "unlisted.cpp"
    unlisted.write_bytes(original)

    bazel("build", "//:format")
    assert source.read_bytes() == header.read_bytes() == original
    bazel("run", "//:format", "--", "--check", error="code should be clang-formatted")
    assert source.read_bytes() == header.read_bytes() == original
    bazel("run", "//:format")
    assert source.read_bytes() == header.read_bytes() == formatted
    bazel("run", "//:format", "--", "--check")

    (root / "example.py").write_text("not valid Python!\n")
    tools = work / "tools"
    tools.mkdir()
    preferred = work / "bin/clang-format"
    preferred.parent.mkdir()
    preferred.write_text("#!/bin/sh\necho 'preferred clang-format' >&2\nexit 1\n")
    preferred.chmod(0o644)
    path = f"--repo_env=PATH={preferred.parent}:{tools}"
    bazel("test", path, "//:unmatched_check")
    bazel("test", path, "//:cpp_only_check", error="Missing clang-format:")
    (tools / "clang-format").symlink_to(shutil.which("clang-format"))
    bazel("test", path, "--test_timeout_filters=moderate", "//:cpp_only_check")
    preferred.chmod(0o755)
    bazel(
        "test",
        path,
        "--test_output=errors",
        "//:cpp_only_check",
        error="preferred clang-format",
    )
    preferred.chmod(0o644)
    bazel("test", path, "//:cpp_only_check")
    repos = work / "base/external"
    assert [p.name.split("+")[-1] for p in repos.glob("*+format_*") if p.is_dir()] == [
        "format_clang_format"
    ]
    bazel("run", "//:custom")
    assert source.read_bytes() == b"int* value;\n"
    assert header.read_bytes() == formatted
    assert unlisted.read_bytes() == original
    bazel("build", "//:invalid", error="Expected a local C/C++ source")
    bazel(
        "build",
        "//:wrong_type",
        error="Expected a local C/C++ source or header, got example.py",
    )
    bazel("build", "//:generated", error="Expected a local source")

    header.write_bytes(original)
    saved = b"int editor_saved;\n"
    (root / "editor-save").write_bytes(saved)
    wrapper = Path("test/format/save_during_write.py").resolve()
    prefix = shlex.join([sys.executable, str(wrapper)])
    bazel(
        "run",
        f"--run_under={prefix}",
        "//:cpp_only",
        error="File changed during formatting:",
    )
    assert {source.read_bytes(), header.read_bytes()} == {formatted, saved}

    check_read_only(bazel, source, header, original, formatted)
    source.unlink()
    source.hardlink_to(unlisted)
    bazel("run", "//:cpp_only", error="Expected a regular workspace file")
    source.unlink()
    source.symlink_to(unlisted)
    bazel("run", "//:format", error="Expected a regular workspace file")
    assert source.is_symlink() and unlisted.read_bytes() == original
    print("Passed: clang-format defaults, overrides, checks and source scope.")
    exercise_defaults(root, bazel)
    exercise_mixed(root, bazel)
    check_invalid_options(root, bazel)


def check_read_only(bazel, source, header, original, formatted):
    source.write_bytes(original)
    header.write_bytes(original)
    header.chmod(0o444)
    try:
        with header.open("r+b"):
            print("Skipped read-only check: process can write mode 0444 files.")
            return
    except PermissionError:
        pass

    log = bazel(
        "run", "//:cpp_only", "--", "--check", error="code should be clang-formatted"
    )
    assert "sub/with space.h" in log
    assert source.read_bytes() == header.read_bytes() == original
    log = bazel("run", "//:cpp_only", error="Cannot update sub/with space.h:")
    assert "Traceback" not in log
    assert source.read_bytes() == header.read_bytes() == original

    header.chmod(0o644)
    header.write_bytes(formatted)
    header.chmod(0o444)
    bazel("run", "//:cpp_only")
    assert source.read_bytes() == header.read_bytes() == formatted


def check_invalid_options(root, bazel):
    options = {
        "config": 'formatters = ["ruff"], clang_config = ":style"',
        "ignore": 'formatters = ["ruff"], prettier_ignore = ":ignored"',
        "internal": 'tools = {"ruff": ":driver"}',
    }
    for name, args in options.items():
        pkg = root / name
        pkg.mkdir()
        rule = "clang_format" if name == "internal" else "format"
        (pkg / "BUILD.bazel").write_text(
            f'load("@aobus_toolchain//rules/format:defs.bzl", "{rule}")\n'
            f'{rule}(name = "bad", srcs = ["x.cpp"], {args})\n'
        )
    log = bazel(
        "build",
        "--keep_going",
        *(f"//{name}:bad" for name in options),
        error="Config override for disabled formatter: clang-format",
    )
    assert "Ignore override for disabled formatter: prettier" in log, log
    assert "no such attribute 'tools'" in log, log


def exercise_defaults(root, bazel):
    pkg = root / "pkg"
    pkg.mkdir()
    (pkg / "BUILD.bazel").write_text("""\
load("@aobus_toolchain//rules/format:defs.bzl", "format")
format(
    name = "defaults",
    srcs = ["check.py", "fixtures/node_modules/demo/data.json", "ignored.json"],
    formatters = ["ruff", "prettier"],
    prettier_config = None,
    prettier_ignore = ":ignored",
    ruff_config = None,
)
""")
    (pkg / "ignored").write_text("pkg/ignored.json\n")
    (pkg / "check.py").write_text("x='ok'\n")
    data = pkg / "fixtures/node_modules/demo/data.json"
    data.parent.mkdir(parents=True)
    data.write_text('{"x":1}\n')
    (pkg / "ignored.json").write_text("not JSON\n")
    bazel(
        "test",
        "--test_output=errors",
        "//pkg:defaults_check_prettier",
        error="Code style issues found",
    )
    bazel("run", "//pkg:defaults")
    assert (pkg / "check.py").read_text() == 'x = "ok"\n'
    assert data.read_text() == '{ "x": 1 }\n'
    assert (pkg / "ignored.json").read_text() == "not JSON\n"
    bazel("test", "--test_output=errors", "//pkg:defaults_check")


def check_invalidation(bazel, tool, diagnostic):
    log = bazel(
        "test",
        "--test_output=errors",
        "--keep_going",
        "//:mixed_check",
        error=diagnostic,
    )
    assert f"FAIL: //:mixed_check_{tool} " in log, log
    assert log.count("(cached) PASSED") == 5, log


def check_files(root, expected):
    for name, text in expected.items():
        assert (root / name).read_bytes() == text.encode(), name


def exercise_mixed(root, bazel):
    config = root / "ruff.toml"
    single = (
        'force-exclude = true\nexclude = ["example.py"]\n'
        '[format]\nquote-style = "single"\n'
    )
    double = '[format]\nquote-style = "double"\n'
    config.write_text(single)
    (root / "docs/sub").mkdir(parents=True)
    (root / "docs/style.json").write_text(
        '{"tabWidth": 4, "overrides": '
        '[{"files": "sub/*.json", "options": {"tabWidth": 6}}]}\n'
    )
    (root / "buildifier.json").write_text('{"type": "build"}\n')
    (root / ".clang-format-ignore").write_text("*.mm\n")
    (root / "ignored").write_text("sub/ignored.def\nsub/ignored.json\n")
    shell_tool = root / "shell-tool"
    shell_tool.symlink_to(shutil.which("shfmt"))
    raw_json = '{\n"value":1}\n'
    original = {
        "example.mm": "int*value;\n",
        "example.py": 'name="Ada"\n',
        "example.bzl": 'my_rule(\n    z = 1,\n    name = "x",\n    a = 2,\n)\n',
        "example.json": raw_json,
        "docs/sub/child.json": raw_json,
        "sub/ignored.def": "int*skip;\n",
        "sub/ignored.json": raw_json,
        "example.nix": "{value=1;}\n",
        "example.sh": "if true; then\necho ok\nfi\n",
    }
    for name, text in original.items():
        (root / name).write_text(text)

    log = bazel(
        "test",
        "--test_output=errors",
        "--keep_going",
        "//:mixed_check",
        error="code should be clang-formatted",
    )
    for diagnostic in (
        "FAIL: //:mixed_check_ruff ",
        "would be reformatted",
        "example.bzl # reformat",
        "Code style issues found",
        "example.nix: not formatted",
        "example.sh.orig",
    ):
        assert diagnostic in log, log
    check_files(root, original)
    log = bazel(
        "run", "//:mixed", "--", "--check", error="code should be clang-formatted"
    )
    assert "would be reformatted" in log and "example.py" in log, log
    check_files(root, original)

    bazel("run", "//:mixed")
    expected = {
        "example.mm": "int *value;\n",
        "example.py": "name = 'Ada'\n",
        "example.bzl": 'my_rule(\n    name = "x",\n    a = 2,\n    z = 1,\n)\n',
        "example.json": '{\n    "value": 1\n}\n',
        "docs/sub/child.json": '{\n      "value": 1\n}\n',
        "sub/ignored.def": original["sub/ignored.def"],
        "sub/ignored.json": raw_json,
        "example.nix": "{ value = 1; }\n",
        "example.sh": "if true; then\n  echo ok\nfi\n",
    }
    check_files(root, expected)
    bazel("run", "--enable_runfiles=no", "//:mixed", "--", "--check")
    bazel("test", "--test_output=errors", "//:mixed_check")
    print("Passed: mixed formatter checks, writeback, configs and ignores.")

    source = root / "example.mm"
    source.write_text(original["example.mm"])
    check_invalidation(bazel, "clang_format", "code should be clang-formatted")
    source.write_text(expected["example.mm"])
    bazel("test", "//:mixed_check_clang_format")

    config.write_text(double)
    check_invalidation(bazel, "ruff", "would be reformatted")
    config.write_text(single)
    bazel("test", "//:mixed_check_ruff")

    shell_tool.unlink()
    shell_tool.write_text("#!/bin/sh\necho 'changed shfmt' >&2\nexit 1\n")
    shell_tool.chmod(0o755)
    check_invalidation(bazel, "shfmt", "changed shfmt")

    source.write_text(original["example.mm"])
    config.write_text(double)
    bazel("run", "//:mixed", error="changed shfmt")
    assert source.read_text() == original["example.mm"]
    assert (root / "example.py").read_text() == expected["example.py"]
    shell_tool.write_text(
        '#!/bin/sh\necho edited > "$BUILD_WORKSPACE_DIRECTORY/example.py"\n'
    )
    bazel("run", "//:mixed", error="File changed during formatting: example.py")
    assert (root / "example.py").read_text() == "edited\n"
    assert source.read_text() == original["example.mm"]
    print("Passed: per-tool cache invalidation, failures and conflicting edits.")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the format tests with Python assertions enabled")
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
