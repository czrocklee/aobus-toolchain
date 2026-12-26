"""Exercise the published analysis rules in an isolated consumer and output base."""

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

from consumer.check_probe import check_probe
from fixture import prepare, workspace


def actions(path):
    decoder = json.JSONDecoder()
    text = path.read_text().strip()
    while text:
        action, end = decoder.raw_decode(text)
        yield action
        text = text[end:].lstrip()


def replace(path, old, new):
    text = path.read_text()
    assert old in text, (path, old)
    path.write_text(text.replace(old, new))


def replay_tidy(root, database, source):
    (root / "compile_commands.json").write_text(database)
    result = subprocess.run(
        ["clang-tidy", "-p", ".", "--config-file=builtin.yaml", source],
        cwd=root,
        check=False,
        text=True,
        capture_output=True,
    )
    assert result.returncode == 0 and "[modernize-use-nullptr]" in result.stdout, result


def check_stdlibs(root, bazel):
    # Use the unwrapped driver so rules_cc probes both real standard libraries.
    compiler = os.environ["DUAL_STDLIB_CLANG"]
    flags = f"--repo_env=BAZEL_CXXOPTS={os.environ['DUAL_STDLIB_CXXOPTS']}"
    bazel(
        "build",
        flags,
        "//:default_stdlib",
        "//:libcxx",
        "//:override_stdlib",
        "//:stdlib_tidy",
        cc=compiler,
    )
    reports = list((root / "bazel-bin/stdlib_tidy").rglob("*.log"))
    assert len(reports) == 3, reports
    assert all("[modernize-use-nullptr]" in report.read_text() for report in reports)
    text = bazel("run", flags, "//:stdlib_commands", cc=compiler)
    commands = json.loads(text)
    assert len(commands) == 3, commands
    for entry in commands:
        args = entry["arguments"]
        paths = [p for p in args if "/include/c++/" in p]
        libcxx = "-DEXPECT_LIBCXX" in args
        assert paths and all(p.endswith("/v1") == libcxx for p in paths), args
    replay_tidy(root, text, "stdlib.cpp")
    print("Passed: Clang standard library selection and database replay.", flush=True)

    # The pinned Nix wrapper still supplies libstdc++ with this driver flag.
    flag = "--cxxopt=-stdlib=libc++"
    bazel("build", flag, "//:core", "//:builtin")
    replay_tidy(root, bazel("run", flag, "//:commands"), "core.cpp")
    print("Passed: Nix wrapper standard library fallback.", flush=True)


def exercise(work):
    manifest = work / "sdk.json"
    tools = work / "tools"
    tools.mkdir()
    root, bazel = prepare(
        work,
        "analysis",
        sys.argv[1:],
        "--repo_env=CLANG_INCLUDE_DIR",
        f"--repo_env=PATH={tools}:{os.environ['PATH']}",
        f"--repo_env=NATIVE_SDK={manifest}",
        compiler="clang",
    )
    for path in [
        *Path("test/analysis").glob("*.h"),
        Path("test/analysis/checks.yaml"),
        Path("test/analysis/variant.bzl"),
        Path("test/format/driver.bzl"),
        Path("test/consumer/Probe.cpp"),
    ]:
        shutil.copy(path, root)
    script = root / "check.py"
    script.write_text("answer = 7\n")
    (root / "shell-tool").symlink_to(shutil.which("clang-tidy"))
    (root / "builtin.yaml").write_text("Checks: '-*,modernize-use-nullptr'\n")
    include = work / "include"
    include.mkdir()
    (include / "number.h").write_text("constexpr int number = 0;\n")
    manifest.write_text(
        json.dumps(
            {"numbers": {"includes": [str(include)], "defines": ["SDK_BONUS=0"]}}
        )
    )

    check_stdlibs(root, bazel)
    names = [
        "core.cpp",
        "-nostdlibinc",
        "-stdlib=libc++",
        "-c",
        "-o",
        "-MD",
        "-MFdeps",
        "-Xclang",
    ]
    forwarded = [
        arg for name in names for arg in ["-Xclang", "-main-file-name", "-Xclang", name]
    ]
    filename_option = r"--per_file_copt=core\.cpp$@" + ",".join(forwarded)

    def check_forwarded(args, *, raw=False):
        start = args.index("-main-file-name") - 1
        for name in names:
            value = ["-Xclang", name]
            if not raw and name.startswith(("-o", "-M", "-Xclang", "-c")):
                value = [f"-Xclang={name}"]
            expected = ["-Xclang", "-main-file-name", *value]
            assert args[start : start + len(expected)] == expected, args
            start += len(expected)

    for cc, target, options in [
        ("gcc", "raw", [r"--per_file_copt=core\.cpp$@-c"]),
        ("clang", "raw", [filename_option, "--features=thin_lto"]),
        (
            "clang",
            "commands",
            [filename_option, "--features=thin_lto", "--cxxopt=-nostdlibinc"],
        ),
    ]:
        text = bazel(
            "run",
            "-c",
            "opt",
            "--save_temps",
            "--repo_env=CLANG_INCLUDE_DIR=/missing",
            *options,
            f"//:{target}",
            cc=cc,
        )
        if target == "commands":
            replay_tidy(root, text, "core.cpp")
        entries = json.loads(text)
        files = sorted(Path(row["file"]).name for row in entries)
        assert files == ["app.cpp", "core.cpp", "generated.c++"], files
        for entry in entries:
            source = Path(entry["file"])
            args = entry["arguments"]
            directory = Path(entry["directory"])
            assert directory == work / "base/execroot/_main"
            assert source.is_file() and args.count(str(source)) == 1, args
            assert set(entry) == {"file", "directory", "arguments", "output"}
            if source.name == "generated.c++":
                assert source.is_relative_to(directory / "bazel-out")
            else:
                assert source.parent == root
            assert args[0] == shutil.which(cc)
            output = args.index(entry["output"])
            assert args[output - 1] == "-o", args
            assert not any(arg.startswith("@") for arg in args)
            if source.name == "core.cpp":
                assert entry["output"].endswith(".pic.o")
                assert "-DLOCAL_VALUE=7" in args and "-std=c++26" in args
                assert "-DSDK_BONUS=0" in args and "-include" in args
                if cc == "gcc":
                    assert args.count("-c") == 2, args
                else:
                    check_forwarded(args, raw=target == "raw")
            else:
                assert "-std=c++20" in args
                assert "-DLOCAL_VALUE=7" not in args and "-DSDK_BONUS=0" not in args
            if cc == "clang":
                index = entry["output"].removesuffix(".o") + ".indexing.o"
                arg = args.index(f"-fthin-link-bitcode={index}")
                args[arg] = f"-fthin-link-bitcode={work / 'replay.indexing.o'}"
            args[output] = str(work / "replay.o")
            args[args.index("-MF") + 1] = str(work / "replay.d")
            subprocess.run(args, cwd=directory, check=True)
        assert not (root / "bazel-bin/app").exists()
    bazel("build", "//:raw", "--cxxopt=@unknown.rsp", error="Unexpanded response file")
    log = work / "actions.json"
    bazel(
        "build",
        "//:builtin",
        "--features=thin_lto",
        "--cxxopt=-nostdlibinc",
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        f"--execution_log_json_file={log}",
    )
    core_modes = [
        "-DNDEBUG" in action["commandArgs"]
        for action in actions(log)
        if action["mnemonic"] == "AobusClangTidy"
        and "core.cpp" in action["commandArgs"]
    ]
    assert sorted(core_modes) == [False, True], core_modes
    reports = list((root / "bazel-bin/builtin").rglob("*.log"))
    assert len(reports) == 5, reports
    for name in ("selected.h", "second.h"):
        report = root / f"bazel-bin/builtin/headers/{name}.log"
        assert name in report.read_text(), report
    assert sum(path.name.startswith("core.") for path in reports) == 2, reports
    for report in reports:
        assert "[modernize-use-nullptr]" in report.read_text(), report
    bazel(
        "build",
        "--nobuild",
        "//:ambiguous",
        error="Expected one local header and one compile for",
    )
    print(
        "Passed: GCC and Clang databases, ThinLTO replay, -nostdlibinc, host runfiles, "
        "multi-config sources and generated headers.",
        flush=True,
    )

    def build(reason, value, compiled=(), linted=(), *options, verify=0):
        products = ["//:app"] if value is not None else []
        bazel(
            "build", *products, "//:lint", f"--execution_log_json_file={log}", *options
        )
        compiles, reports = [], []
        verifications = 0
        for action in actions(log):
            if action["mnemonic"] == "AobusClangTidyConfig":
                verifications += 1
            if action["mnemonic"] == "CppCompile":
                compiles.append(action["targetLabel"].removeprefix("//:"))
            if action["mnemonic"] == "AobusClangTidy":
                args = action["commandArgs"]
                main = args[args.index("--") - 1]
                reports.append(main)
                expected = "--//:profile=ubsan" in options and main != "app.cpp"
                assert ("-fsanitize=undefined" in args) == expected, args
                if filename_option in options and main != "app.cpp":
                    check_forwarded(args)
        assert verifications == verify, (reason, verifications, verify)
        assert sorted(compiles) == sorted(compiled), (reason, compiles, compiled)
        assert sorted(reports) == sorted(linted), (reason, reports, linted)
        if value is None:
            assert not (root / "bazel-bin/app").exists()
        else:
            assert subprocess.check_output(
                ["bazel-bin/app"], cwd=root, text=True
            ).strip() == str(value)
        print(f"Passed: {reason}: compiled {compiles}, analyzed {reports}", flush=True)

    def verify(*expected, args=("//:verify",), error=None):
        bazel(
            "test",
            *args,
            "--keep_going",
            f"--execution_log_json_file={log}",
            error=error,
        )
        tests = []
        for action in actions(log):
            mnemonic = action["mnemonic"]
            assert mnemonic not in (
                "CppCompile",
                "AobusClangTidyConfig",
                "AobusClangTidy",
            ), action
            # Bazel also records XML generation as TestRunner.
            if mnemonic == "TestRunner" and action["commandArgs"][0].endswith(
                "/test-setup.sh"
            ):
                tests.append(action["targetLabel"])
        assert sorted(tests) == sorted(expected), tests

    core = ["core.cpp", "unused.h"]
    all_files = [*core, "app.cpp"]
    plugin = ["libProbe.so"]
    build("lint alone", None, plugin, all_files, verify=1)
    outputs = bazel("cquery", "--output=files", "//:lint").splitlines()
    reports = [work / "base/execroot/_main" / path for path in outputs]
    assert len(reports) == 3 and all(path.is_file() for path in reports), reports
    (report,) = [path for path in reports if path.name.startswith("core.")]
    assert any(path.name == "unused.h.log" for path in reports), reports
    assert any(path.name.startswith("app.") for path in reports), reports
    version = subprocess.check_output(["llvm-config", "--version"], text=True).strip()
    diagnostics = [path.read_text() for path in reports]
    for text in diagnostics:
        check_probe(text, version)
    verify("//:lint", "//:scripts_ruff")
    test_log = root / "bazel-testlogs/lint/test.log"
    output = test_log.read_text()
    assert output.count("[consumer-probe]") == len(reports), output
    assert all(text in output for text in diagnostics), output
    assert not (root / "bazel-bin/app").exists()
    verify()
    verify("//:lint", "//:scripts_ruff", args=("//:verify", "--nocache_test_results"))
    script.write_text("print(undefined_name)\n")
    verify("//:scripts_ruff", error="FAIL: //:scripts_ruff")
    assert "F821" in (root / "bazel-testlogs/scripts_ruff/test.log").read_text()
    script.write_text("answer = 8\n")
    verify("//:scripts_ruff")
    verify("//:lint", "//:lint", args=("//:lint", "--test_sharding_strategy=forced=2"))
    shards = [
        (test_log.parent / f"shard_{i}_of_2/test.log").read_text() for i in (1, 2)
    ]
    assert sorted(log.count("[consumer-probe]") for log in shards) == [1, 2], shards
    for text in diagnostics:
        assert sum(log.count(text) for log in shards) == 1, (text, shards)
    print(
        "Passed: combined lint tests, sharded diagnostics and isolated Ruff failures.",
        flush=True,
    )
    build("cold application", 7, ["app", "core"])
    build("warm", 7)
    if "ALT_LLVM_CONFIG" in os.environ:
        llvm_config = os.environ["ALT_LLVM_CONFIG"]
        alternate = subprocess.check_output(
            [llvm_config, "--version"], text=True
        ).strip()
        assert alternate != version, "The SDK switch needs two distinct LLVM versions"
        # Shadow the selected tools without changing PATH or cleaning the output base.
        (tools / "llvm-config").symlink_to(llvm_config)
        bazel("build", "//:lint", error="Expected matching LLVM 23 tools")
        (tools / "clang-tidy").symlink_to(os.environ["ALT_CLANG_TIDY"])
        bazel("build", "//:lint", error=f"Version.inc to match LLVM {alternate}")
        includes = f"--repo_env=CLANG_INCLUDE_DIR={os.environ['ALT_CLANG_INCLUDE_DIR']}"
        build(f"LLVM {alternate}", 7, plugin, all_files, includes, verify=1)
        check_probe(report.read_text(), alternate)
        (tools / "llvm-config").unlink()
        (tools / "clang-tidy").unlink()
        build(f"restore LLVM {version}", 7, plugin, all_files, verify=1)
        check_probe(report.read_text(), version)
    ubsan = ["-c", "dbg", "--//:profile=ubsan"]
    build("UBSan", 7, ["app", "core"], all_files, *ubsan, verify=1)
    build("restore fastbuild", 7)
    replace(root / "app.cpp", "answer()", "answer() + 1")
    build("caller source", 8, ["app"], ["app.cpp"])
    replace(root / "core.h", "adjustment = 0", "adjustment = 1")
    build("public header", 9, ["app", "core"], all_files)
    replace(root / "input.h", "offset = 0", "offset = 1")
    build("private generated header", 10, ["core"], core)
    replace(root / "unused.h", "unused = 1", "unused = 2")
    build("unread declared header", 10, [], core)
    replace(include / "number.h", "number = 0", "number = 1")
    build("SDK header", 11, ["core"], core)
    replace(manifest, "SDK_BONUS=0", "SDK_BONUS=1")
    build("SDK manifest", 12, ["core"], core)
    build("forwarded driver switches", 12, ["core"], core, filename_option)
    build("restore flags", 12, ["core"], core)
    replace(root / "Probe.cpp", "consumer probe matched", "new message")
    build("plugin", 12, plugin, all_files, verify=1)
    updated = check_probe(report.read_text(), version, "new message")
    config = root / "checks.yaml"
    replace(config, "consumer-probe", "modernize-use-nullptr")
    build("check selection", 12, [], all_files, verify=1)
    assert (
        "[modernize-use-nullptr]" in report.read_text()
        and "new message" not in report.read_text()
    )
    verify("//:lint")
    assert "[modernize-use-nullptr]" in test_log.read_text()
    assert "[consumer-probe]" not in test_log.read_text()
    config.write_text("Checks: '-*,consumer-probe'\nWarningsAsErrors: '*'\n")
    diagnostic = f"error: {updated} [consumer-probe,-warnings-as-errors]"
    bazel("build", "//:lint", error=diagnostic)
    bazel("test", "//:verify", error=diagnostic)
    config.write_text("Checks: '-*,consumer-probe,unknown-rule'\n")
    bazel("build", "//:lint", error="unknown-rule")
    bazel("test", "//:verify", error="unknown-rule")
    print("Passed: warnings as errors and unknown checks fail the suite build.")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the analysis tests with Python assertions enabled")
    with workspace() as work:
        exercise(work)
