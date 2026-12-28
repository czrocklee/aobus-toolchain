"""Build and run a consumer of this checkout with the native host toolchain."""

import json
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

from consumer.check_probe import check_probe
from fixture import bazel_command, workspace

CHECKOUT = Path(__file__).resolve().parents[1]
WINDOWS = sys.platform == "win32"
MACOS = sys.platform == "darwin"


def use_tools(directory, *names):
    os.environ["PATH"] = str(directory) + os.pathsep + os.environ["PATH"]
    for name in names:
        selected = shutil.which(name)
        assert selected and (directory / name).samefile(selected), (name, selected)


def configure(tools):
    if tools:
        use_tools(tools, "bazel.exe" if WINDOWS else "bazel")
    if WINDOWS:
        return tools / "llvm/bin/clang-tidy.exe", [
            "--repo_env=USE_CLANG_CL=0",
            "--enable_runfiles=no",
            f"--repo_env=WINDOWS_LLVM_SDK={tools / 'llvm'}",
            f"--repo_env=LLVM_COMPRESSION_LIBS={tools / 'compression'}",
        ]

    flags = ["--repo_env=PATH", "--action_env=PATH", "--repo_env=CLANG_INCLUDE_DIR"]
    if MACOS:
        use_tools(tools / "llvm/bin", "clang", "clang-tidy", "llvm-config")
        os.environ["CLANG_INCLUDE_DIR"] = str(tools / "llvm/include")
        sdk = subprocess.check_output(
            ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True
        ).strip()
        linker = subprocess.check_output(["xcrun", "--find", "ld"], text=True).strip()
        os.environ["SDKROOT"] = sdk
        flags += [
            "--repo_env=BAZEL_NO_APPLE_CPP_TOOLCHAIN=1",
            "--repo_env=BAZEL_USE_LEGACY_MACOS_TOOLCHAIN=1",
            "--repo_env=SDKROOT",
            "--action_env=SDKROOT",
            # Clang lists SDKSettings.json in depfiles. Let rules_cc discover
            # the SDK root without putting it ahead of the standard headers.
            f"--repo_env=BAZEL_CXXOPTS=--no-default-config:-stdlib=libc++:-isysroot:{sdk}:-idirafter:{sdk}",
            f"--repo_env=BAZEL_LINKOPTS=--no-default-config:-isysroot:{sdk}:--ld-path={linker}",
            "--macos_minimum_os=15.0",
            "--host_macos_minimum_os=15.0",
        ]
    flags.append(f"--repo_env=CC={shutil.which('clang')}")
    return shutil.which("clang-tidy"), flags


def analyze(root, command, source="app.cpp"):
    flags = ["-std=c++20"]
    if WINDOWS:
        flags = [
            "--driver-mode=cl",
            "/nologo",
            "/TP",
            "/std:c++20",
            "/EHsc",
            "/Zc:__cplusplus",
            "/X",
        ]
    return subprocess.run(
        [*command, "--use-color=false", source, "--", *flags],
        cwd=root,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )


def strict(root, tidy):
    command = [tidy, "--config-file=bazel-bin/strict.json"]
    subprocess.run([*command, "--verify-config"], cwd=root, check=True)
    clean = analyze(root, command)
    assert clean.returncode == 0, clean
    source = (root / "app.cpp").read_text()
    (root / "bad.cpp").write_text(source.replace("return 0;", "return 42;"))
    bad = analyze(root, command, "bad.cpp")
    assert bad.returncode == 1, bad
    diagnostic = "[readability-magic-numbers,-warnings-as-errors]"
    assert bad.stdout.count(diagnostic) == 1, bad.stdout
    assert "[clang-diagnostic-error]" not in bad.stdout, bad.stdout
    print(
        "Passed: strict profile accepted the app and rejected a magic number.",
        flush=True,
    )


def check_migration(root, checker):
    path = root / "migration.cpp"
    original = path.read_text()
    assert "video::toMillis(60)" in original
    expected = original.replace("wall::toMillis(1)", "wall::toMilliseconds(1)").replace(
        "toMillis(2)", "::timing::toMilliseconds(2)"
    )
    command = [*checker, "--config={}", "--checks=-*,consumer-use-milliseconds"]
    fixed = analyze(root, [*command, "--fix"], path.name)
    diagnostic = "use 'timing::toMilliseconds' instead of 'timing::toMillis'"
    assert fixed.returncode == 0 and fixed.stdout.count("warning:") == 2, fixed
    assert fixed.stdout.count(f"{diagnostic} [consumer-use-milliseconds]") == 2, fixed
    updated = path.read_text()
    assert updated == expected, updated
    clean = analyze(root, [*command, "--warnings-as-errors=*"], path.name)
    assert clean.returncode == 0, clean
    print("Passed: fixed both calls and left video::toMillis untouched.", flush=True)


def add_external_host(root):
    # The host must belong to a dependency: a root target already gets /I.
    checker = root.parent / "checker"
    checker.mkdir()
    (checker / "Probe.cpp").write_text(
        "#include <version>\n" + (root / "Probe.cpp").read_text()
    )
    (checker / "MODULE.bazel").write_text("""\
module(name = "checker")
bazel_dep(name = "aobus_toolchain")
windows_llvm_sdk = use_repo_rule("@aobus_toolchain//rules/llvm:repositories.bzl", "windows_llvm_sdk")
windows_llvm_sdk(name = "windows_llvm_sdk")
""")
    (checker / "BUILD.bazel").write_text("""\
load("@aobus_toolchain//rules/llvm:defs.bzl", "clang_tidy_host")
clang_tidy_host(name = "probe_tidy", srcs = ["Probe.cpp"], visibility = ["//visibility:public"])
""")
    with (root / "MODULE.bazel").open("a") as module:
        module.write(
            'bazel_dep(name = "checker")\n'
            'local_path_override(module_name = "checker", path = "../checker")\n'
        )


def check_msvc(root, bazel):
    # _MSVC_LANG cannot distinguish latest from preview or detect duplicate /std flags.
    result = bazel(
        "aquery",
        "--output=jsonproto",
        "--features=-compiler_param_file",
        "mnemonic(CppCompile, //:app + //:native + //:probe_tidy)",
        stdout=subprocess.PIPE,
    )
    graph = json.loads(result.stdout)
    targets = {t["id"]: t["label"] for t in graph["targets"]}
    assert set(targets.values()) == {"//:app", "//:native", "//:probe_tidy"}, targets
    for action in graph["actions"]:
        target = targets[action["targetId"]]
        expected = "/std:c++20" if target == "//:app" else "/std:c++latest"
        modes = [arg for arg in action["arguments"] if arg.startswith("/std:")]
        assert modes == [expected], (target, modes)

    def reject(target, option, diagnostic="incompatible MSVC ABI"):
        bad = bazel(
            "build",
            rf"--per_file_copt=Probe\.cpp$@{option}",
            target,
            check=False,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert bad.returncode and diagnostic in bad.stdout, bad.stdout

    reject("//:probe_tidy", "/GR")
    reject("//:probe_tidy", "/D_ITERATOR_DEBUG_LEVEL=1")

    # Adding /I. to find the ABI guard would shadow the standard <version>.
    version = root / "version"
    shadowed = "consumer file shadowed the standard version header"
    version.write_text(f"#error {shadowed}\n")
    host = "@checker//:probe_tidy"
    bazel("build", host)
    reject(host, "/GR")
    reject(host, "/I.", shadowed)
    version.unlink()


def exercise(work, tidy, flags):
    root = work / "root"
    root.mkdir()
    for name in [
        "BUILD.bazel",
        "MODULE.bazel",
        "app.cpp",
        "migration.cpp",
        "native.cpp",
        "Probe.cpp",
        "sample data.json",
    ]:
        shutil.copy(CHECKOUT / "test/consumer" / name, root)
    shutil.copy(CHECKOUT / "MODULE.bazel.lock", root)
    with (root / "MODULE.bazel").open("a") as module:
        module.write(
            f'\nlocal_path_override(module_name = "aobus_toolchain", path = "{CHECKOUT.as_posix()}")\n'
        )

    if WINDOWS:
        add_external_host(root)

    def bazel(command, *args, check=True, **options):
        return subprocess.run(
            [*bazel_command(work), command, "--lockfile_mode=error", *flags, *args],
            cwd=root,
            check=check,
            text=True,
            **options,
        )

    sdk_env = "WINDOWS_LLVM_SDK" if WINDOWS else "CLANG_INCLUDE_DIR"
    missing = f"--repo_env={sdk_env}={work / 'missing'}"
    bazel("test", missing, "--test_output=errors", "//:native", "//:strict")
    bazel("run", missing, "//:app")
    banner = subprocess.check_output([tidy, "--version"], text=True)
    print(banner, flush=True)
    strict(root, tidy)
    if WINDOWS:
        version = "23.1.3"
        assert f"LLVM version {version}" in map(str.strip, banner.splitlines()), banner
        check_msvc(root, bazel)
        bazel(
            "build",
            "-c",
            "dbg",
            "--cxxopt=-DEXPECT_ASSERTIONS",
            "//:app",
            "//:probe_tidy",
        )
        checker = [root / "bazel-bin/probe_tidy.exe"]
    else:
        version = subprocess.check_output(
            ["llvm-config", "--version"], text=True
        ).strip()
        bazel("build", "//:Probe")
        library = root / "bazel-bin" / ("libProbe.dylib" if MACOS else "libProbe.so")
        if MACOS:
            assert version == "23.1.7", version
            arch = subprocess.check_output(
                ["lipo", "-archs", library], text=True
            ).strip()
            assert arch == platform.machine(), arch
        checker = [tidy, f"--load={library}"]
    result = analyze(root, [*checker, "--config={}", "--checks=-*,consumer-probe"])
    assert result.returncode == 0 and result.stdout.count("warning:") == 1, result
    print("Passed:", check_probe(result.stdout, version))
    check_migration(root, checker)
    bazel("run", "//:migration")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run with Python assertions enabled")
    if len(sys.argv) != (2 if WINDOWS or MACOS else 1):
        sys.exit(f"usage: {sys.argv[0]}" + (" TOOLS_DIR" if WINDOWS or MACOS else ""))
    tools = Path(sys.argv[1]).resolve() if WINDOWS or MACOS else None
    tidy, flags = configure(tools)
    with workspace() as work:
        exercise(work, tidy, flags)
