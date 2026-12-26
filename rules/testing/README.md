# Test Linux C++ applications

Use the [rules module](../../README.md#try-the-rules) with Bazel 9.2.0. Keep the test framework, interpreter, test selection and coverage policy in the consumer. The [example](../../test/suite/BUILD.bazel) uses the same library in a Catch2 unit test and an application launched by Python.

Keep Bazel's default Linux runfiles tree enabled for Python process tests and the LCOV merger. If an rc file disables it, pass `--enable_runfiles=yes`. A manifest alone cannot resolve the script's `$(rootpath ...)` arguments or the merger's JAR, even with an absolute JDK path.

## Catch2 with `cc_test`

Use the upstream `cc_test` rule. Catch2 3.16.1 understands Bazel's test filter and writes individual cases to `test.xml`. No generated test list or second test runner is needed.

If Catch2 comes from a package manager, put it in a separate [Linux SDK manifest](../linux/README.md) so an ordinary application build does not require the test SDK. Link the main archive before the implementation archive. If the tests define their own `main`, omit `libCatch2Main.a`.

```json
{
  "catch2": {
    "testonly": true,
    "includes": ["/opt/catch2/include"],
    "static": ["/opt/catch2/lib/libCatch2Main.a", "/opt/catch2/lib/libCatch2.a"]
  }
}
```

In `MODULE.bazel`:

```starlark
linux_sdk = use_repo_rule("@aobus_toolchain//rules/linux:sdk.bzl", "linux_sdk")
linux_sdk(name = "test_sdk", manifest_env = "TEST_SDK")
```

In the package containing `:core` and `:app`:

```starlark
load("@aobus_toolchain//rules/testing:defs.bzl", "python_process_test")
load("@rules_cc//cc:cc_test.bzl", "cc_test")

cc_test(
    name = "unit",
    srcs = ["unit.cpp"],
    deps = [":core", "@test_sdk//:catch2"],
)

python_process_test(
    name = "integration",
    script = "check.py",
    data = [":app", "input.txt"],
    args = ["$(rootpath :app)", "$(rootpath input.txt)"],
)
```

```sh
export TEST_SDK="$PWD/test-sdk.json"
bazel test --repo_env=TEST_SDK --test_env=PATH //:unit //:integration
bazel test --repo_env=TEST_SDK --test_filter='[negative]' //:unit
```

Use a Catch2 tag present in your tests. The second invocation should list only matching cases in `bazel-testlogs/unit/test.xml`. For a literal comma in a Catch2 name, use `\,` even inside shell quotes.

## Python process tests

`python_process_test` runs `python3 -I` through upstream `sh_test`. It is for standard-library scripts, not Python packages. Use `py_test` instead for Python dependency management. No Python distribution is downloaded by this rule. Put the desired interpreter on the test `PATH`; in a Nix derivation add Python to `nativeBuildInputs`. Use immutable tool paths so interpreter changes invalidate test results.

Declare every binary and runtime file in `data`. Paths from `$(rootpath ...)` are relative to the test's initial working directory. Resolve them before changing directories or spawning children elsewhere. Use `TEST_TMPDIR` for scratch files. Preserve inherited coverage environment variables when launching a child process. See [check.py](../../test/suite/check.py) for a complete driver.

## C++ coverage

The following command collects C++ coverage from both the Catch2 binary and the application executed by Python. It does not measure Python lines. Set `JAVA_HOME` to a local JDK 21 and use a matching GCC and `gcov` on `PATH`. Adjust the instrumentation filter to the library labels in your project.

```sh
merger=@aobus_toolchain//rules/testing:lcov_merger
bazel coverage --repo_env=CC="$(command -v gcc)" --repo_env=PATH \
  --repo_env=JAVA_HOME --tool_java_runtime_version=local_jdk \
  --repo_env=TEST_SDK --action_env=PATH --test_env=PATH \
  --coverage_output_generator="$merger" --coverage_report_generator="$merger" \
  --combined_report=lcov --instrumentation_filter='^//:core$' \
  //:unit //:integration
```

For Clang, replace `gcc` with `clang`, put matching `llvm-profdata` and `llvm-cov` on `PATH`, and add `--repo_env=BAZEL_USE_LLVM_NATIVE_COVERAGE=1 --experimental_use_llvm_covmap --experimental_generate_llvm_lcov`. Run coverage separately from sanitizers and LTO.

The optional merger runs the same [pinned coverage generator](../../MODULE.bazel) as Bazel 9.2.0 using the selected Java runtime. It avoids building a Java launcher with prebuilt `javac` and `ijar` binaries that may not run on NixOS. Both generator flags are needed. The first coverage build requires the generator archive; the [offline test fixture](../../nix/README.md) runs `bazel test`, not `bazel coverage`.

Check `bazel-testlogs/<target>/coverage.dat` for each test and `bazel-out/_coverage/_coverage_report.dat` for the merged report. A passing test alone does not establish coverage. The [archive check](../../test/suite.py) checks hits unique to each test, sums on lines reached by both tests and one deliberately missed branch. The two compilers can count executable lines differently. GCC 16 emits gcov JSON v2, which this merger reads with a version warning.
