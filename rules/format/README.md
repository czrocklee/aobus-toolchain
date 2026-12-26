# Format selected sources with Bazel

After [adding the rules module](../../README.md#try-the-rules), choose the files and formatters in the consumer's `BUILD.bazel`. For a C++ project:

```starlark
load("@aobus_toolchain//rules/format:defs.bzl", "format")

format(
    name = "format",
    srcs = glob(["*.cpp", "*.h"], allow_empty = True),
    formatters = ["clang-format"],
)
```

```sh
bazel test //:format_check --test_output=errors  # Read-only, cached by tool.
bazel run //:format -- --check                  # Read-only, always run.
bazel run //:format                             # Apply changes.
```

The example selects files in the current package directory and needs at least one match overall. For recursive selection, restrict the patterns to source directories such as `src/**/*.cpp`. A workspace-wide `**/*.cpp` can pick up Bazel's own output symlinks after the first build.

Use `--keep_going` with `bazel test` to see failures from independent formatters in one invocation. Each check defaults to Bazel's `short` timeout. For larger file sets, pass `timeout = "moderate"`, `"long"` or `"eternal"` to `format`. `bazel build //:format` only prepares the launcher. The writer is `manual`; the checks participate in recursive tests unless you set `tags = ["manual"]`.

To check documentation without loading native formatters, give it a separate target. Combine the two suites for `bazel test //:verify`:

```starlark
format(
    name = "docs",
    srcs = ["README.md"],
    formatters = ["prettier"],
)

test_suite(
    name = "verify",
    tests = [":docs_check", ":format_check"],
)
```

`bazel test //:docs_check` only needs Prettier and its runtime in addition to Bazel and the Python launcher.

## Choose tools and styles

`formatters` is required. Names must be distinct. Only pass tool, config and ignore overrides for enabled formatters. Setting a config to `None` is the same as omitting it. Files for disabled tools and unrecognized extensions are skipped. A selected formatter with no matching sources does not run. For a mixed project, define a filegroup such as `:sources` and choose only the tools you use:

```starlark
format(
    name = "format",
    srcs = [":sources"],
    formatters = ["clang-format", "ruff", "buildifier", "prettier"],
    clang_config = ":.clang-format",
    prettier_config = ":.prettierrc.json",
    prettier_ignore = ":.prettierignore",
    ruff_config = ":pyproject.toml",
)
```

| Formatter      | Selected files                                                                     | Default and overrides                                                    |
| -------------- | ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| `clang-format` | C/C++ sources, headers and fragments, Objective-C/C++ (`.m`, `.mm`), `.def`        | [LLVM style](.clang-format); `clang_config`, `clang_ignore`              |
| `ruff`         | `.py`, `.pyi`                                                                      | [Ruff defaults](ruff.toml); `ruff_config`                                |
| `buildifier`   | `BUILD`, `WORKSPACE`, `.bazel`, `.bzl`                                             | Formatting only, lint off; `buildifier_config`                           |
| `prettier`     | Markdown, MDX, JSON, JSONC, YAML, CSS, SCSS, Less, HTML, JavaScript and TypeScript | [Prettier defaults](prettier.json); `prettier_config`, `prettier_ignore` |
| `nixfmt`       | `.nix`                                                                             | Tool defaults                                                            |
| `shfmt`        | `.sh`, `.bash`, `.bats`                                                            | Two-space indentation                                                    |

See [the extension list](../private/source_tools.bzl) for exact spellings. `srcs` takes local source labels and filegroups. `glob` stops at Bazel package boundaries; expose filegroups in subpackages rather than assuming a root glob covers them. Generated and external files cannot be formatted. `bazel run` rejects source paths through symlinks and files with multiple hard links.

Pass self-contained configuration files as labels. A consumer's `.clang-format`, `.editorconfig`, `.gitignore` or `.prettierignore` does not implicitly replace the declared policy. To share a configuration across packages, export it from its package and pass a label such as `//:.clang-format`. Ignore patterns are relative to the workspace root, not the package containing the ignore file. Exclude other files in `srcs`.

Ruff checks and formats `.py` and `.pyi` files selected in `srcs` even when `force-exclude = true` and `exclude` matches them. To skip a file, remove it from `srcs`.

Prettier checks files selected in `srcs` even under `node_modules`, for example a checked-in test fixture. Keep installed dependencies out of `srcs` or exclude them with `prettier_ignore`.

Prettier matches `overrides[].files` relative to the configuration file's directory. For example, `"sub/*.json"` in `//docs:style.json` matches `docs/sub/page.json`. An external Prettier configuration is applied from the workspace root.

## Dependencies and caching

Use Python 3 on `PATH` for the launcher. Bazel finds enabled formatters on the host `PATH`. `--repo_env=PATH` passes that path to repository rules, not to tests. If the test environment cannot find `python3` or an interpreter such as `node` for an npm-installed Prettier, use a self-contained wrapper or `bazel test --test_env=PATH //:format_check`.

A C++-only selection does not need Ruff, Node.js, Prettier, a compiler or an LLVM SDK. The rules install nothing. The [development shell](../../shell.nix) includes all six tools for testing this repository, not as consumer dependencies.

To use a pinned executable instead of looking up a host tool, pass a mapping such as `tools = {"ruff": "//tools:ruff"}`. The label must provide an executable or a single executable file. Declare runtime data in its runfiles. Use the same versions in development and CI. Host interpreters, shared libraries and other files behind a host wrapper are not tracked transitively; use a fixed environment or declared tool targets. The tested platform is Linux x86-64 with Bazel 9.2.

The `<name>_check` suite contains one test per enabled formatter, for example `//:format_check_clang_format`. Each test receives just its matching sources, tool and configuration inputs. Changing a Python file need not rerun clang-format.

`format` runs tools on temporary copies. Checks and unchanged files need only read access. After all tools succeed, the writer verifies that it can open every file needing changes for writing and that the contents still match the original before applying any edits. It compares each file again just before writing it. Writeback is not atomic and does not lock out concurrent writers. A conflict or I/O error during writeback can leave earlier edits in place.

## Standalone clang-format

Use `clang_format` for a strict C/C++ file list and native ignore discovery:

```starlark
load("@aobus_toolchain//rules/format:defs.bzl", "clang_format")

clang_format(
    name = "cpp_format",
    srcs = ["main.cpp"],
    config = ":.clang-format",
)
```

Omit `config` for the bundled LLVM style. This launcher runs `clang-format` from `PATH` directly in the workspace, honors native `.clang-format-ignore` discovery and rejects unrelated file types. Use `bazel run //:cpp_format -- --check` to check without writing. Choose `format` instead for a cacheable test suite.
