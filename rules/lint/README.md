# Lint selected sources with Bazel

After [adding the rules module](../../README.md#try-the-rules), declare a suite in the consumer's `BUILD.bazel`. A Python-only project needs Python 3 and Ruff on `PATH`, not the other linters or an LLVM SDK.

```starlark
load("@aobus_toolchain//rules/lint:defs.bzl", "lint")

lint(
    name = "lint",
    srcs = ["check.py"],
    linters = ["ruff"],
)
```

```sh
bazel test //:lint --test_output=errors --keep_going
bazel test //:lint_ruff --nocache_test_results
```

`lint` creates a native test suite and a `<name>_<linter>` test for each selected tool. A failing tool fails its test. Use `--keep_going` to see the other failures. Checks participate in recursive tests unless you pass `tags = ["manual"]`. Each test defaults to a `short` timeout; pass `timeout = "moderate"`, `"long"` or `"eternal"` for larger jobs.

## Select inputs and policy

List local files or filegroups in `srcs`. The list must resolve to at least one file, but it can include unrelated file types. Each test receives only its matching sources and explicitly declared inputs. Generated and external sources are not supported. A selected linter with no inputs does not run and need not be installed. List each tool once and pass overrides only for enabled tools.

```starlark
lint(
    name = "lint_sources",
    srcs = [":sources"],
    linters = [
        "ruff", "shellcheck", "buildifier", "actionlint",
        "taplo", "statix", "deadnix", "markdownlint",
    ],
    ruff_config = ":pyproject.toml",
    shellcheck_config = ":.shellcheckrc",
    shellcheck_srcs = ["scripts/helpers"],
    buildifier_config = ":.buildifier.json",
    actionlint_config = ":.github/actionlint.yaml",
    actionlint_shellcheck = True,
    markdownlint_config = ":.markdownlint.json",
    tools = {"ruff": "//tools:ruff"},
)
```

All config labels are optional. Omit them for the tool defaults. Pass self-contained files: indirect configuration imports, installed packages and files outside the declared inputs are not tracked. Tests run in a temporary directory on copies of the selected sources, not in the checkout. They do not apply fixes. Use [format](../format/README.md) for formatting and writeback.

- **Ruff** (`.py`, `.pyi`): runs `ruff check` with no cache or fixes, even if the config requests fixes. By default, `lint` skips `.in` files for Ruff. If your templates parse as Python before expansion, set `templates = True` to include only `*.py.in` among those files. Explicit `srcs` take precedence over ignore files and `force-exclude`. Use per-file ignores or remove files from `srcs`.
- **ShellCheck** (`.sh`, `.bash`, `.bats`): ShellCheck checks every file in `shellcheck_srcs` alongside matching `srcs`. Use it for files of any extension, including extensionless helpers. These files are checked even when no `srcs` match. The search path includes the workspace root and each script's directory. The rule does not enable unrestricted external sourcing.
- **Statix** and **deadnix** (`.nix`): `statix` checks Nix expressions for common mistakes and simplifications. `deadnix` reports unused bindings and arguments. Both check only the staged sources, including hidden files, and fail on syntax errors or invalid UTF-8. Neither evaluates the expressions or applies fixes.
- **markdownlint** (`.md`, `.markdown`): use the `markdownlint` executable from `markdownlint-cli`. Pass `markdownlint_config` for project rules. Without it, the CLI uses its default rules. The launcher isolates user and parent directory settings, `markdownlint_*` environment variables and ignore files. The CLI always merges `/etc/markdownlintrc` and `/etc/markdownlint/config` if present, so the test rejects hosts with either file rather than silently changing the policy.
- **Taplo** (`.toml`): checks TOML syntax and conflicting keys, not formatting or application-specific settings. The test ignores `TAPLO_CONFIG`, automatic config discovery and schema references in the document. It does not download schemas.
- **Buildifier** (`BUILD`, `WORKSPACE`, `.bazel`, `.bzl`): reports syntax errors and lint warnings, not formatting differences. Include both sides of a `load` in `srcs` for cross-file checks. Buildifier resolves `//` from the staged workspace root even if you omit `MODULE.bazel`.
- **Actionlint** (`.yml` and `.yaml` directly in `.github/workflows/` at the workspace root): set `actionlint_shellcheck = True` to check inline shell scripts with ShellCheck. This uses `tools["shellcheck"]` or the host executable, even if `"shellcheck"` is not in `linters`. Inline checks do not follow `source` into host files. `shellcheck_config` applies only to standalone files. By default, Actionlint invokes neither ShellCheck nor Pyflakes. It runs outside Git checkouts and does not validate calls against local reusable workflow definitions. If the temporary directory is inside a checkout, the launcher uses `/tmp` instead.

Bazel resolves enabled host tools on the repository `PATH` (`--repo_env=PATH`). Set `--test_env=PATH` if the test needs a different interpreter path. For pinned tools, `tools` accepts executable targets with declared runfiles or single executable files. Changing the contents of a selected source, config, executable or declared runtime file invalidates the affected test. Use `--nocache_test_results` after a permission-only change to a source or tool override: Bazel may reuse the previous result. Use the same tool versions in CI and development: a host wrapper's undeclared dependencies are not part of its cache key. The [development shell](../../shell.nix) supplies all supported linters on Linux x86-64.

## Combine with C++ checks

C++ analysis needs configured compile actions, not a list of source files. Combine `:lint_sources` with a `clang_tidy_test` and, optionally, a [custom plugin](../llvm/README.md):

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy_test")

clang_tidy_test(
    name = "lint_cpp",
    targets = [":app"],
    config = ":checks.yaml",
    plugin = ":libChecks.so",
)

test_suite(
    name = "verify",
    tests = [":lint_sources", ":lint_cpp"],
)
```

Put the `load` statements at the top of the BUILD file. If you test with multiple compilers, add `tags = ["manual"]` to both `:lint_cpp` and `:verify` to keep the Clang check out of `bazel build //...` and `bazel test //...`. See [Run as a test](../analysis/README.md#run-as-a-test).

With the [Clang and SDK settings](../analysis/README.md#build-native-reports) for `:app`, run `bazel test //:verify --keep_going --test_output=errors`. `bazel test //:lint_sources` still runs independently of the C++ toolchain. See the [combined consumer](../../test/analysis/BUILD.bazel) for a working example.
