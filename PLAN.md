# Migration gates

[Shared Bazel rules](README.md) replace duplicated build mechanisms, not project ownership. Aobus, aobus-tidy and Nest each own a root module, lockfile, SDK selection, tests and release cycle. No shared rule may depend on a product checkout. A passing experiment on a source snapshot is not a product migration.

## Shared infrastructure

- Keep the `aobus_toolchain` module and lockfile at the repository root and the rules under `rules/`. Each consumer pins a [tested commit on `main`](RELEASING.md#choose-a-commit) in its root module. Verify [upgrades and rollbacks](RELEASING.md#upgrade-or-roll-back-a-consumer) with the product's own tests and installed binaries. Test [module migrations](RELEASING.md#migrate-an-older-consumer) and their reversal separately.
- Start with upstream `rules_cc`. Share compiler discovery or registration only when a second project needs the same behavior. Keep upstream overrides and patches in each root.
- Require the [native consumer](README.md#native-consumer-checks) to build, test and run on Linux x86-64, both macOS architectures and Windows x64. Check the diagnostic itself, not just the host's exit status. A direct clang-tidy invocation does not establish support for Bazel analysis actions outside Linux.
- [Switch between both LLVM installations](README.md#check-this-checkout) without cleaning the output base. Reject incompatible tools, headers and ABI flags. Keep the SDK optional for ordinary targets. Test [Linux profiles](rules/linux/profiles.md) against the effective flags, including package-manager wrappers. Check archive links, runtime instrumentation and execution tools separately before adding another compiler or platform.
- Check [compile commands and native reports](rules/analysis/README.md) against the selected compiler and generated inputs. Measure executed actions after changing sources, headers, SDKs, build settings, plugins and check configuration. Each consumer owns its header mappings and chooses a built-in profile or custom configuration and any extra checks.
- Keep [formatting](rules/format/README.md) opt-in per tool. Verify that a single-language consumer resolves only its selected tools, that source, config and executable changes invalidate the right checks, and that a failed formatter leaves sources alone.
- Combine [source lint](rules/lint/README.md) with plugin-backed clang-tidy tests. Check per-tool cache invalidation, diagnostic propagation and reuse of native analysis actions without linking the application.
- Verify [Catch2 and process tests](rules/testing/README.md) both as Bazel targets and in the Nix sandbox. Check filtered case names and compare per-test C++ coverage with the combined report. Keep installation checks separate from runfiles tests.
- Keep Nix dependency snapshots specific to the consumer, configuration and platform. Validate the [offline fixture](nix/README.md) without any product source tree.

## aobus-tidy

Publish `@aobus_tidy//:plugin` as a manual target built with `clang_tidy_plugin`. The plugin needs `aobus_toolchain` as a regular module dependency so it also builds from a consumer. Keep the existing `:module`, `:sources` and `:headers` usable without the LLVM SDK. Do not make the toolchain depend on aobus-tidy.

Consumers pin the two modules independently. Use `plugin = "@aobus_tidy//:plugin"` to load the plugin. Use `options = "@aobus_tidy//:options"` for the shared selection or `extra_checks` to enable individual checks. For project-specific overrides, call `aobus_options` from `@aobus_tidy//:options.bzl` and pass the resulting target via `options`. Test both pins in a consumer with a known diagnostic. Keep plugin-specific decisions about overlapping LLVM checks in the plugin's opt-in options or the consumer, not in the toolchain.

Migrate the project's fixtures, self-lint and source packaging to Bazel. Compare registration, option defaults and per-case diagnostics against the same revision built with CMake. Check header independence without a forced precompiled header. Replace the CMake consumer example and document the interface change before retiring CMake.

## Nest

Keep the pinned Nix C++ dependencies and native x86-64 and AArch64 builds. Verify offline Bazel inputs in the Nix sandbox, the Catch2, process and web suites, and the installed binaries outside Bazel runfiles. Preserve the web directory and NixOS module, exclude test executables, and check the runtime closure. Neither the package nor its ordinary builds require clang-tidy. Retire CMake after parity on both platforms.

## Aobus

Before replacing any formatting command, compare the selected files, output bytes and failing checks on an isolated snapshot. Preserve product styles and exclusions, including documentation-only checks. Keep Git selection, environment setup and generated MSVC settings separate from the shared formatting rules.

Adopt the rules separately from any adoption of aobus-tidy. Keep product warnings, platform exceptions, source ownership and lint policy local. Validate target and execution configurations, full declared lint inputs and upgrades that change only a dependency pin. Require a passing macOS plugin load on both architectures before adoption. On Windows, build the [static host](rules/llvm/README.md#windows-x64-static-host) with the product's checks and verify a diagnostic against the product's own compile flags and headers. Built-in strict checks alone do not exercise registration.
