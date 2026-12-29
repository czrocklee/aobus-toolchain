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


def add_external_checker(root):
    # Build a dependency's checker with its own angle-included headers. A root
    # host already gets /I. and would miss a broken MSVC forced include.
    sdk = "windows_llvm_sdk" if WINDOWS else "llvm_sdk"
    repo = "windows_llvm_sdk" if WINDOWS else "local_llvm_sdk"
    binary = "clang_tidy_host" if WINDOWS else "clang_tidy_plugin"
    third = root.parent / "third"
    (third / "include").mkdir(parents=True)
    (third / "MODULE.bazel").write_text(
        'module(name = "third")\nbazel_dep(name = "rules_cc", version = "0.2.27")\n'
    )
    (third / "BUILD.bazel").write_text("""\
load("@rules_cc//cc:defs.bzl", "cc_library")
[cc_library(
    name = name,
    hdrs = ["include/Third.h", "include/Config.h"],
    strip_include_prefix = "include",
    features = features,
    visibility = ["//visibility:public"],
) for name, features in [("ordinary", []), ("system", ["system_include_paths"])]]
""")
    (third / "include/Third.h").write_text("void thirdParty(int unused) {}\n")
    checker = root.parent / "checker"
    (checker / "include").mkdir(parents=True)
    # The first dependency wins unless it explicitly exports system headers.
    (third / "include/Config.h").write_text("#define SELECTED_CONFIG 41\n")
    (checker / "include/Config.h").write_text("#define SELECTED_CONFIG 83\n")
    (checker / "Ordinary.cpp").write_text("""\
#include <Config.h>
static_assert(SELECTED_CONFIG == 41);
#ifdef THIRD_WARNING
#include <Third.h>
#endif
""")
    (checker / "Probe.cpp").write_text(
        "#include <Config.h>\nstatic_assert(SELECTED_CONFIG == 83);\n"
        "#include <Checker.h>\n#include <Third.h>\n" + (root / "Probe.cpp").read_text()
    )
    (checker / "include/Checker.h").write_text("""\
#include <version>
#ifdef CHECKER_WARNING
void checkParameter(int unused) {}
#endif
""")
    (checker / "MODULE.bazel").write_text(f"""\
module(name = "checker")
bazel_dep(name = "third")
bazel_dep(name = "aobus_toolchain")
bazel_dep(name = "rules_cc", version = "0.2.27")
{sdk} = use_repo_rule("@aobus_toolchain//rules/llvm:repositories.bzl", "{sdk}")
{sdk}(name = "{repo}")
""")
    (checker / "BUILD.bazel").write_text(f"""\
load("@aobus_toolchain//rules/llvm:defs.bzl", "{binary}")
load("@rules_cc//cc:defs.bzl", "cc_library")
cc_library(
    name = "headers",
    hdrs = ["include/Checker.h", "include/Config.h"],
    strip_include_prefix = "include",
)
{binary}(
    name = "ordinary",
    srcs = ["Ordinary.cpp"],
    deps = ["@third//:ordinary", ":headers"],
    visibility = ["//visibility:public"],
)
{binary}(
    name = "probe_tidy",
    srcs = ["Probe.cpp"],
    deps = ["@third//:system", ":headers"],
    visibility = ["//visibility:public"],
)
""")
    with (root / "MODULE.bazel").open("a") as module:
        module.write(
            'bazel_dep(name = "checker")\n'
            'local_path_override(module_name = "checker", path = "../checker")\n'
            'local_path_override(module_name = "third", path = "../third")\n'
        )


def reject_build(bazel, diagnostic, *args):
    bad = bazel(
        "build",
        *args,
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    assert bad.returncode and diagnostic in bad.stdout, bad.stdout
    return bad.stdout


def query_actions(bazel, expression, *flags):
    result = bazel(
        "aquery", *flags, "--output=jsonproto", expression, stdout=subprocess.PIPE
    )
    graph = json.loads(result.stdout)
    targets = {t["id"]: t["label"] for t in graph["targets"]}
    return [(targets[a["targetId"]], a) for a in graph["actions"]]


def compile_actions(bazel, labels, *flags):
    expression = f"mnemonic(CppCompile, {' + '.join(labels)})"
    actions = query_actions(bazel, expression, *flags)
    actual = {target for target, _ in actions}
    assert actual == set(labels), actual
    return actions


def check_plugin_flags(bazel, *, gcc=False):
    flags = ["--repo_env=CC=gcc", "-c", "opt"] if gcc else []
    labels = ["//:Probe", "//:app", "//:native"]
    for target, action in compile_actions(bazel, labels, *flags):
        args = action["arguments"]
        strict = target == "//:Probe" and not gcc
        assert ("-Werror" in args) == strict, args
        assert ("-Wno-error=unused-command-line-argument" in args) == strict, args
        mapped = strict and not MACOS
        mappings = [a for a in args if a.startswith("--warning-suppression-mappings=")]
        assert len(mappings) == int(mapped), args
        assert ("-Rpass-analysis=^$" in args) == mapped, args


def check_msvc_flags(bazel):
    # Inspect the actual host invocation. Only expand the applications' flags.
    apps = ["//:app", "//:native"]
    actions = compile_actions(bazel, ["//:probe_tidy"])
    actions += compile_actions(bazel, apps, "--features=-compiler_param_file")
    for target, action in actions:
        args = action["arguments"]
        assert not any(arg.startswith("@") for arg in args), (target, args)
        # _MSVC_LANG cannot distinguish latest from preview or detect duplicate /std flags.
        expected = "/std:c++20" if target == "//:app" else "/std:c++latest"
        modes = [arg for arg in args if arg.startswith("/std:")]
        assert modes == [expected], (target, modes)
        if target != "//:probe_tidy":
            assert "/WX" not in args, args
            continue

        assert {"/W4", "/WX", "/external:W0"} <= set(args), args
        paths = [a.lower() for a in args if a.startswith("/external:I")]
        assert any(p.endswith("windows_llvm_sdk/include") for p in paths), paths
        env = {e["key"]: e["value"] for e in action["environmentVariables"]}
        includes = env["INCLUDE"].replace("\\", "/").lower()
        for family in ("/vc/tools/msvc/", "/windows kits/"):
            if family in includes:
                assert any(family in p for p in paths), paths


def build_msvc(bazel, *args):
    # /WX does not turn driver warnings about split /external:I paths into errors.
    result = bazel(
        "build", *args, check=False, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
    )
    print(result.stdout, end="", flush=True)
    assert result.returncode == 0, result.returncode
    assert "D9024" not in result.stdout and "D9027" not in result.stdout


def stack_reserve(tidy, executable):
    headers = subprocess.check_output(
        [tidy.with_name("llvm-readobj.exe"), "--file-headers", executable], text=True
    )
    for line in headers.splitlines():
        key, _, value = line.partition(":")
        if key.strip() == "SizeOfStackReserve":
            return int(value, 0)
    raise AssertionError(headers)


def check_msvc(root, bazel):
    def reject(target, option, diagnostic="incompatible MSVC ABI"):
        flag = rf"--per_file_copt=Probe\.cpp$@{option}"
        return reject_build(bazel, diagnostic, flag, target)

    check_msvc_flags(bazel)
    reject("//:probe_tidy", "/GR")
    reject("//:probe_tidy", "/D_ITERATOR_DEBUG_LEVEL=1")

    # PostVisitStmt instantiates isSameMethod for every statement kind.
    # DenseMap::clear scans 32-bit words for nontrivial values. MSVC uses
    # separate intrinsics for 64-bit words. Keep C4702 fatal in the checker.
    with (root.parent / "checker/Probe.cpp").open("a") as probe:
        probe.write("""
#include <clang/AST/RecursiveASTVisitor.h>
#include <llvm/ADT/DenseMap.h>
#include <llvm/ADT/bit.h>
#include <cstdint>
#include <cstdio>
#include <string>
struct PostOrderVisitor : clang::RecursiveASTVisitor<PostOrderVisitor> {
    bool shouldTraversePostOrder() const { return true; }
};
bool visit(clang::Stmt* statement) {
    return PostOrderVisitor{}.TraverseStmt(statement);
}
int scan64(std::uint64_t value) {
    return llvm::countr_zero(value) + llvm::countl_zero(value);
}
void clearEntries(llvm::DenseMap<unsigned, std::string>& entries) {
    entries.clear();
#ifdef CHECKER_UNREACHABLE
    return;
    std::puts("unreachable");
#endif
}
""")

    # Adding /I. to find the ABI guard would shadow the standard <version>.
    version = root / "version"
    shadowed = "consumer file shadowed the standard version header"
    version.write_text(f"#error {shadowed}\n")
    host = "@checker//:probe_tidy"
    ordinary = "@checker//:ordinary"
    build_msvc(bazel, host, ordinary)
    reject(host, "/GR")
    # Put the consumer directory before the toolchain's explicit /external:I paths.
    reject_build(bazel, shadowed, "--cxxopt=/I.", host)
    version.unlink()

    # A level-4 warning in the checker's own angle-included header must still
    # fail even though Bazel places the entire module under external/.
    reject(host, "/DCHECKER_WARNING", "C4100")
    output = reject(host, "/DCHECKER_UNREACHABLE", "C4702")
    assert any(
        "Probe.cpp(" in line and "C4702" in line for line in output.splitlines()
    ), output
    reject_build(bazel, "C4100", "--cxxopt=/DTHIRD_WARNING", ordinary)


def check_plugin_warnings(root, bazel):
    if not MACOS:
        check_plugin_flags(bazel, gcc=True)
    check_plugin_flags(bazel)
    checker = "@checker//:probe_tidy"
    ordinary = "@checker//:ordinary"
    unused = "--cxxopt=-Wunused-parameter"
    bazel("build", unused, checker, ordinary)
    diagnostic = "[-Werror,-Wunused-parameter]"
    reject_build(bazel, diagnostic, unused, "--cxxopt=-DTHIRD_WARNING", ordinary)
    reject_build(bazel, diagnostic, unused, "--cxxopt=-DCHECKER_WARNING", checker)
    probe = root / "Probe.cpp"
    original = probe.read_text()
    probe.write_text("[[deprecated]] void oldApi() {}\nvoid caller() { oldApi(); }\n")
    reject_build(bazel, "[-Werror,-Wdeprecated-declarations]", "//:Probe")
    if not MACOS:
        check_plugin_replay(root, bazel)
        check_inlined_loop(root, bazel)
    probe.write_text(original)


def check_plugin_commands(bazel, option, remark):
    result = bazel(
        "run", f"{option}={remark}", "//:plugin_commands", stdout=subprocess.PIPE
    )
    (entry,) = json.loads(result.stdout)
    args = entry["arguments"]
    assert "-Werror" in args, args
    assert [a for a in args if a.startswith("-Rpass-analysis")] == [remark], args
    (mapping,) = [
        a.split("=", 1)[1]
        for a in args
        if a.startswith("--warning-suppression-mappings=")
    ]
    with (Path(entry["directory"]) / mapping).open(newline="") as stream:
        text = stream.read()
    roots = [
        a
        for a in args
        if ("/include/c++/" in a or "/include/g++-v" in a)
        and (Path(a) / "bits/stl_algo.h").is_file()
    ]
    assert roots, args
    escapes = str.maketrans({c: "\\" + c for c in r"\*?[]{}"})
    for path in roots:
        assert f"src:{path.translate(escapes)}/bits/stl_algo{{,base}}.h" in text, text


def check_plugin_replay(root, bazel):
    # The database describes the actual compile. Only native clang-tidy replay
    # should drop the rule's warning policy, not a user's explicit -Werror.
    check_plugin_commands(bazel, "--copt", "-Rpass-analysis")
    check_plugin_commands(bazel, "--cxxopt", "-Rpass-analysis=inline")
    with (root / "BUILD.bazel").open("a") as build:
        build.write("""\
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy")
clang_tidy(name = "report", targets = [":Probe"], config = "report.yaml")
""")
    config = root / "report.yaml"
    checks = "Checks: '-*,bugprone-assert-side-effect,clang-diagnostic-deprecated-declarations'\n"
    config.write_text(checks + "WarningsAsErrors: ''\n")
    bazel("build", "//:report")
    (report,) = (root / "bazel-bin/report").rglob("*.log")
    assert "[clang-diagnostic-deprecated-declarations]" in report.read_text()
    reject_build(bazel, "Found compiler error(s)", "--cxxopt=-Werror", "//:report")
    # Per-file options follow the rule's -Werror. The last user option wins.
    per_file = r"--per_file_copt=Probe\.cpp$@"
    reject_build(
        bazel,
        "error: 'oldApi' is deprecated",
        per_file + "-Wno-error,-Werror",
        "//:report",
    )
    bazel("build", per_file + "-Werror,-Wno-error", "//:report")
    config.write_text(checks + "WarningsAsErrors: '*'\n")
    reject_build(
        bazel,
        "[clang-diagnostic-deprecated-declarations,-warnings-as-errors]",
        "//:report",
    )


def check_inlined_loop(root, bazel):
    # Clang needs a real header, not just #line, to recover the location of
    # an inlined loop. Use the same impossible request in every header.
    own = "checker/include/c++/16/bits/stl_algo.h"
    headers = [
        own,
        "sysroot/usr/include/c++/16/bits/stl_algobase.h",
        "sysroot/usr/lib/gcc/target/16/include/g++-v16/bits/stl_algo.h",
    ]
    sources = ["Loop.cpp", *headers]
    with (root / "BUILD.bazel").open("a") as build:
        build.write(f'\nclang_tidy_plugin(name = "Loop", srcs = {sources!r})\n')
    for header in headers:
        path = root / header
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("""\
[[gnu::always_inline]] inline void visit(int count, void (*use)(int)) {
#pragma clang loop vectorize(enable)
  for (int i = 0; i < count; ++i) use(i);
}
""")

    def include(header):
        (root / "Loop.cpp").write_text(
            f'#include "{header}"\n'
            "void caller(int n, void (*use)(int)) { visit(n, use); }\n"
        )

    opt = ["-c", "opt", "--cxxopt=-g0", "//:Loop"]
    for header in headers:
        include(header)
        if header == own:
            reject_build(bazel, "[-Werror,-Wpass-failed", *opt)
        else:
            bazel("build", *opt)
    # Request split ThinLTO for the whole build. Only the application should
    # use its separate backend; the plugin must still honor its mapping.
    thin = "--features=thin_lto"
    bazel("build", thin, "--copt=-fuse-ld=lld", *opt)
    expression = "mnemonic(CcLtoBackendCompile, //:app + //:Loop)"
    backends = {target for target, _ in query_actions(bazel, expression, thin)}
    assert backends == {"//:app"}, backends

    # Let rules_cc discover a literal SDK root. An unescaped [24] would
    # suppress warnings in the adjacent checker directory instead of the SDK.
    base = root.parent / "toolchain:linux"
    for name in ["sdk[24]", "sdk2", "sdk{current}", "sdk=current"]:
        path = base / name / "include/c++/16/bits/stl_algo.h"
        path.parent.mkdir(parents=True)
        shutil.copy(root / own, path)

    def toolchain(name):
        sdk = base / name / "include/c++/16"
        flags = [f"-I{base}", "-isystem", str(sdk)]
        opts = ":".join(flag.replace("%", "%%").replace(":", "%:") for flag in flags)
        return f"--repo_env=BAZEL_CXXOPTS={opts}"

    include("bits/stl_algo.h")
    bazel("build", toolchain("sdk{current}"), *opt)
    bazel("build", toolchain("sdk[24]"), *opt)
    include("sdk2/include/c++/16/bits/stl_algo.h")
    reject_build(bazel, "[-Werror,-Wpass-failed", toolchain("sdk[24]"), *opt)
    reject_build(
        bazel, "Clang warning mappings cannot encode", toolchain("sdk=current"), *opt
    )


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

    add_external_checker(root)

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
        visitor = tidy.parents[1] / "include/clang/AST/RecursiveASTVisitor.h"
        original = visitor.read_bytes()
        check_msvc(root, bazel)
        build_msvc(
            bazel,
            "-c",
            "dbg",
            "--cxxopt=-DEXPECT_ASSERTIONS",
            "//:app",
            "//:probe_tidy",
        )
        assert visitor.read_bytes() == original, f"Modified SDK header: {visitor}"
        checker = [root / "bazel-bin/probe_tidy.exe"]
        assert stack_reserve(tidy, checker[0]) == 10_000_000
        assert stack_reserve(tidy, root / "bazel-bin/app.exe") != 10_000_000
    else:
        version = subprocess.check_output(
            ["llvm-config", "--version"], text=True
        ).strip()
        check_plugin_warnings(root, bazel)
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
