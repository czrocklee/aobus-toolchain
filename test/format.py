"""Exercise formatting in an isolated consumer of the rules archive."""

import shlex
import shutil
import sys
from pathlib import Path

from fixture import prepare, workspace


def exercise(work):
    root, bazel = prepare(
        work,
        "format",
        sys.argv[1:],
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        "--test_env=TAPLO_CONFIG=.taplo.toml",
        compiler="clang",
        merge_output=True,
    )
    shutil.copy("test/format/driver.bzl", root)
    (root / ".clang-format").write_text(
        "BasedOnStyle: LLVM\nPointerAlignment: Middle\n"
    )
    (root / "project.yaml").write_text("BasedOnStyle: LLVM\nQualifierAlignment: Left\n")
    source = root / "example.cpp"
    formatted = source.read_bytes()
    original = b"struct Example{const int*value=nullptr;};\n"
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
    (root / "template.h.in").write_bytes(original)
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
    assert (
        source.read_bytes() == b"struct Example {\n  const int *value = nullptr;\n};\n"
    )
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
    srcs = ["check.cpp", "check.py", "fixtures/node_modules/demo/data.json", "ignored.json"],
    formatters = ["clang-format", "ruff", "prettier"],
    clang_config = ":style.yaml",
    prettier_config = None,
    prettier_ignore = ":ignored",
    ruff_config = None,
)
""")
    (pkg / "ignored").write_text("pkg/ignored.json\n")
    (pkg / "style.yaml").write_text("BasedOnStyle: LLVM\n")
    (pkg / "check.cpp").write_text("int*value;\n")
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
    assert (pkg / "check.cpp").read_text() == "int *value;\n"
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
    assert log.count("(cached) PASSED") == 6, log


def check_files(root, expected):
    for name, text in expected.items():
        assert (root / name).read_bytes() == text.encode(), name


def check_invalid_utf8(root, bazel, expected):
    other = root / "example.mm"
    for tool, name, invalid in (
        ("taplo", "data[1].toml", b"# \xe2\x82"),
        ("prettier", "docs/guide.markdown", b"# Guide \xff\n"),
    ):
        source = root / name
        source.write_bytes(invalid)
        error = f"Invalid UTF-8: {name}"
        bazel("test", "--test_output=errors", f"//:mixed_check_{tool}", error=error)
        bazel("run", "//:mixed", "--", "--check", error=error)
        assert source.read_bytes() == invalid

        other.write_bytes(b"int*value;\n")
        bazel("run", "//:mixed", error=error)
        assert source.read_bytes() == invalid
        assert other.read_bytes() == b"int*value;\n"
        source.write_text(expected[name])
        other.write_text(expected["example.mm"])
    print("Passed: Taplo and Prettier reject invalid UTF-8 without writing edits.")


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
        ".taplo.toml": 'exclude=["**/data*.toml"]\n',
        "alejandra.toml": 'indentation = "FourSpaces"\n',
        "data%20set.toml": "y=2\n",
        "data[1].toml": 'x="\ufffd"\n',
        "example.mm": "int*value;\n",
        "template.h.in": "int*HEADER_NAME;\n",
        "template.py.in": 'name="@NAME@"\n',
        "unrelated.in": "not valid Python!\n",
        "example.py": 'name="Ada"\n',
        "example.bzl": 'my_rule(\n    z = 1,\n    name = "x",\n    a = 2,\n)\n',
        "example.json": raw_json,
        "docs/.clang-format": "BasedOnStyle:   LLVM\n",
        "docs/.clang-tidy": "InheritParentConfig:   true\n",
        "docs/.clangd": "CompileFlags:   {Add: [-Wall]}\n",
        "docs/.prettierrc": "tabWidth:   8\n",
        "docs/card.hbs": "<p>{{  title  }}</p>\n",
        "docs/card.vue": "<template><p>{{title}}</p></template>\n",
        "docs/guide.markdown": "#   Guide \ufffd\n",
        "docs/query.graphql": "query Card{title}\n",
        "docs/settings.json5": "{enabled:true}\n",
        "docs/sub/child.json": raw_json,
        "sub/ignored.def": "int*skip;\n",
        "sub/ignored.json": raw_json,
        "example.nix": "{items=[1 2];value=1;}\n",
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
        "template.h.in",
        "template.py.in",
        "would be reformatted",
        "example.bzl # reformat",
        "Code style issues found",
        "docs/guide.markdown",
        "docs/.clang-format",
        "Requires formatting: ./example.nix",
        "example.sh.orig",
        "the file is not properly formatted",
        "data%20set.toml",
        "data[1].toml",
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
        **original,
        ".taplo.toml": 'exclude = ["**/data*.toml"]\n',
        "data%20set.toml": "y = 2\n",
        "data[1].toml": 'x = "\ufffd"\n',
        "example.mm": "int* value;\n",
        "template.h.in": "int* HEADER_NAME;\n",
        "template.py.in": "name = '@NAME@'\n",
        "example.py": "name = 'Ada'\n",
        "example.bzl": 'my_rule(\n    name = "x",\n    a = 2,\n    z = 1,\n)\n',
        "example.json": '{\n    "value": 1\n}\n',
        "docs/.clang-format": "BasedOnStyle: LLVM\n",
        "docs/.clang-tidy": "InheritParentConfig: true\n",
        "docs/.clangd": "CompileFlags: { Add: [-Wall] }\n",
        "docs/.prettierrc": "tabWidth: 8\n",
        "docs/card.hbs": "<p>{{title}}</p>",
        "docs/card.vue": "<template>\n    <p>{{ title }}</p>\n</template>\n",
        "docs/guide.markdown": "# Guide \ufffd\n",
        "docs/query.graphql": "query Card {\n    title\n}\n",
        "docs/settings.json5": "{ enabled: true }\n",
        "docs/sub/child.json": '{\n      "value": 1\n}\n',
        "example.nix": "{\n  items = [1 2];\n  value = 1;\n}\n",
        "example.sh": "if true; then\n  echo ok\nfi\n",
    }
    check_files(root, expected)
    bazel("run", "--enable_runfiles=no", "//:mixed", "--", "--check")
    check_invalid_utf8(root, bazel, expected)
    bazel("test", "--test_output=errors", "//:mixed_check")
    print("Passed: mixed formatter checks, writeback, configs and ignores.")

    nix = root / "example.nix"
    nix.write_text("{value=;}\n")
    check_invalidation(bazel, "alejandra", "example.nix: unexpected")
    assert nix.read_text() == "{value=;}\n"
    nix.write_text(expected["example.nix"])
    bazel("test", "//:mixed_check_alejandra")

    for name, tool, diagnostic in (
        ("example.mm", "clang_format", "code should be clang-formatted"),
        (".taplo.toml", "taplo", "the file is not properly formatted"),
    ):
        source = root / name
        source.write_text(original[name])
        check_invalidation(bazel, tool, diagnostic)
        source.write_text(expected[name])
        bazel("test", f"//:mixed_check_{tool}")

    config.write_text(double)
    check_invalidation(bazel, "ruff", "would be reformatted")
    config.write_text(single)
    bazel("test", "//:mixed_check_ruff")

    shell_tool.unlink()
    shell_tool.write_text("#!/bin/sh\necho 'changed shfmt' >&2\nexit 1\n")
    shell_tool.chmod(0o755)
    check_invalidation(bazel, "shfmt", "changed shfmt")

    source = root / "example.mm"
    source.write_text(original["example.mm"])
    config.write_text(double)
    bazel("run", "//:mixed", error="changed shfmt")
    assert source.read_text() == original["example.mm"]
    assert (root / "example.py").read_text() == expected["example.py"]
    shell_tool.write_text(
        '#!/bin/sh\necho "name = \'Eve\'" > "$BUILD_WORKSPACE_DIRECTORY/example.py"\n'
    )
    bazel("run", "//:mixed", error="File changed during formatting: example.py")
    assert (root / "example.py").read_text() == "name = 'Eve'\n"
    assert source.read_text() == original["example.mm"]
    print("Passed: per-tool cache invalidation, failures and conflicting edits.")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the format tests with Python assertions enabled")
    with workspace() as work:
        exercise(work)
