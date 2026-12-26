"""Verify the archive's native test results and per-test C++ coverage."""

import os
import shlex
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from fixture import prepare

UNIT_CASES = ["negative input is invalid", "zero earns no points"]


def check_cases(path, expected):
    (suite,) = ET.parse(path).findall("testsuite")
    assert suite.get("tests") == str(len(expected)), path.read_text()
    assert suite.get("failures") == suite.get("errors") == "0", path.read_text()
    assert suite.get("skipped", "0") == "0", path.read_text()
    assert not any(
        node.tag in {"failure", "error", "skipped"} for node in suite.iter()
    ), path.read_text()
    cases = suite.findall("testcase")
    assert sorted(case.attrib["name"] for case in cases) == expected, path.read_text()
    assert all(case.attrib["status"] == "run" for case in cases), path.read_text()


def check_hits(path, code, conditions, returns):
    report = path.read_text()
    sources = {}
    branches = {}
    summary = []
    source = None
    for line in report.splitlines():
        if line.startswith("SF:"):
            source = line[3:]
            assert source in {"value.cpp", "value.h"} and source not in sources, report
            sources[source] = {}
        elif line == "end_of_record":
            source = None
        elif line.startswith("DA:"):
            number, count, *_ = line[3:].split(",")
            assert int(number) not in sources[source], report
            sources[source][int(number)] = int(count)
        elif source == "value.cpp" and line.startswith("BRDA:"):
            number, block, branch, count = line[5:].split(",")
            key = (int(number), block, branch)
            assert key not in branches, report
            branches[key] = 0 if count == "-" else int(count)
        elif source == "value.cpp" and line.startswith(("BRF:", "BRH:")):
            summary.append(line)

    def lines(prefix):
        return [i for i, line in enumerate(code, 1) if line.strip().startswith(prefix)]

    hits = sources["value.cpp"]
    tests = lines("if (")
    assert [hits.get(i) for i in tests] == conditions, report
    assert [hits.get(i) for i in lines("return ")] == returns, report

    expected = []
    for i, total, taken in zip(tests, conditions, returns[:-1], strict=True):
        expected.extend([(i, taken), (i, total - taken)])
    actual = [(i, count) for (i, _, _), count in branches.items()]
    assert sorted(actual) == sorted(expected), report
    covered = sum(count > 0 for _, count in expected)
    assert summary == [f"BRF:{len(expected)}", f"BRH:{covered}"], report


def prepare_suite(work, compiler, archive_args):
    root, bazel = prepare(
        work,
        "suite",
        archive_args,
        "--incompatible_no_implicit_file_export",
        "--test_env=PATH",
        "--repo_env=TEST_SDK",
        "--repo_env=CLANG_INCLUDE_DIR=/missing",
        "--test_output=errors",
        compiler=compiler,
        merge_output=True,
    )
    for name in ["check.py", "value.h", "input.txt"]:
        shutil.copy(Path("test/suite") / name, root)
    return root, bazel


def check_results(logs):
    check_cases(logs / "unit/test.xml", UNIT_CASES)
    check_cases(logs / "integration/test.xml", ["integration"])
    log = (logs / "integration/test.log").read_text()
    assert "Integration passed: score is 14" in log.splitlines(), log


def exercise(work, compiler, reports):
    root, bazel = prepare_suite(work, compiler, sys.argv[1:])
    # Keep the pin-only upgrade fixture loadable with the previous archive.
    (root / "no_args.py").write_text("import sys\nassert len(sys.argv) == 1\n")
    with (root / "BUILD.bazel").open("a") as build:
        build.write(
            '\npython_process_test(name = "no_args", script = "no_args.py", '
            "args = None, data = None)\n"
        )
    logs = root / "bazel-testlogs"
    xml = logs / "unit/test.xml"
    bazel("test", "//...")
    check_results(logs)
    bazel("test", "--test_filter=[negative]", "//:unit")
    check_cases(xml, UNIT_CASES[:1])
    sample = root / "input.txt"
    sample.write_text("8\n")
    bazel("test", "//:integration", error=r"Unexpected score: '16\n'")
    sample.write_text("7\n")

    merger = "@aobus_toolchain//rules/testing:lcov_merger"
    coverage = [
        "coverage",
        "--combined_report=lcov",
        "--instrumentation_filter=^//:core$",
        "--repo_env=JAVA_HOME",
        f"--coverage_output_generator={merger}",
        f"--coverage_report_generator={merger}",
    ]
    if compiler == "clang":
        coverage += [
            "--repo_env=BAZEL_USE_LLVM_NATIVE_COVERAGE=1",
            "--experimental_use_llvm_covmap",
            "--experimental_generate_llvm_lcov",
        ]
    bazel(*coverage, "--tool_java_runtime_version=local_jdk", "//...")
    check_results(logs)
    code = (root / "value.cpp").read_text().splitlines()
    combined = root / "bazel-out/_coverage/_coverage_report.dat"
    check_hits(logs / "unit/coverage.dat", code, [2, 1, 0], [1, 1, 0, 0])
    check_hits(logs / "integration/coverage.dat", code, [1, 1, 1], [0, 0, 0, 1])
    check_hits(combined, code, [3, 2, 1], [1, 1, 0, 1])
    reports.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(combined, reports / f"{compiler}.lcov")
    for test in ["unit", "integration"]:
        shutil.copyfile(logs / test / "test.xml", reports / f"{compiler}-{test}.xml")
    print(
        f"Passed: {compiler} Catch2 selection, process runfiles and merged LCOV.",
        flush=True,
    )

    if compiler == "gcc":
        jdk = root / "jdk"
        java = Path(os.environ["JAVA_HOME"]) / "bin/java"
        wrapper = jdk / "bin/java"
        wrapper.parent.mkdir(parents=True)
        wrapper.write_text(
            f"""#!/bin/sh
printf '%s\\n' "LCOV Java: $0" >&2
exec {shlex.quote(str(java))} "$@"
"""
        )
        wrapper.chmod(0o755)
        (jdk / "BUILD.bazel").write_text(
            'load("@rules_java//java/toolchains:java_runtime.bzl", "java_runtime")\n'
            f'java_runtime(name = "jdk", java_home = {str(jdk)!r})\n'
            'toolchain(name = "absolute", toolchain = ":jdk", '
            'toolchain_type = "@bazel_tools//tools/jdk:runtime_toolchain_type")\n'
        )
        bazel(
            *coverage,
            "--tool_java_runtime_version=absolute_jdk",
            "--extra_toolchains=//jdk:absolute",
            "//:unit",
        )
        log = (logs / "unit/test.log").read_text()
        assert f"LCOV Java: {wrapper}" in log.splitlines(), log
        check_cases(xml, UNIT_CASES)
        check_hits(combined, code, [2, 1, 0], [1, 1, 0, 0])
        print("Passed: LCOV merger with an absolute Java executable.", flush=True)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the suite with Python assertions enabled")
    for compiler in ["gcc", "clang"]:
        with tempfile.TemporaryDirectory() as directory:
            exercise(Path(directory), compiler, Path("dist/coverage"))
