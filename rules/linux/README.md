# Use an installed Linux C++ SDK

Use this rule when a package manager has already selected and installed the inputs for a native Linux build. It does not discover packages, run a compiler probe or register a toolchain. The consumer must select packages compatible with its compiler and target.

After adding the [rules module](../../README.md#try-the-rules), declare a repository in the consumer's `MODULE.bazel`:

```starlark
linux_sdk = use_repo_rule("@aobus_toolchain//rules/linux:sdk.bzl", "linux_sdk")
linux_sdk(name = "sdk", manifest_env = "NATIVE_SDK")
```

Generate a JSON manifest from trusted package-manager outputs. Each key becomes a C++ dependency label: the target using the following interface needs only `deps = ["@sdk//:api"]`.

```json
{
  "api": {
    "includes": ["/opt/probe/include"],
    "static": ["/opt/probe/lib/libapi.a"],
    "deps": ["runtime"]
  },
  "runtime": {
    "shared": ["/opt/probe/lib/libprobe.so.2"],
    "defines": ["PROBE_API=2", "PROBE_NAME=\"Probe SDK\""]
  }
}
```

Pass the absolute manifest path with `bazel build --repo_env=NATIVE_SDK="$PWD/sdk.json" //:app`. Do not put machine-specific paths in the rules module. A Nix derivation can write the manifest with `builtins.toJSON` using different outputs for headers and libraries.

- Package names start with a letter and may contain letters, digits, `_`, `-`, `.` and `+`. `deps` names other packages in the same manifest. Split optional packages into a separate repository if they are not always installed: the importer checks all paths together.
- `includes`, `static` and `shared` are ordered lists of absolute paths. Point each include root at a dedicated header tree. The importer rejects `BUILD` and `BUILD.bazel` files at the root or anywhere below it because Bazel stops collecting headers at package boundaries. Bazel exports the headers under each root and treats it as a system include directory.
- `defines` lists public preprocessor definitions without `-D`. `linkopts` lists additional arguments for the compiler driver at link time. **Each string is one literal argument.** Use JSON escaping only. The example defines `PROBE_NAME` as the C++ string literal `"Probe SDK"`. A `linkopts` entry such as `"-Wl,-rpath,$ORIGIN/my libs"` stays one argument. Do not add shell quoting or double `$`: even `$(COMPILATION_MODE)` is passed literally, not expanded by Bazel.
- `testonly: true` restricts the interface to test targets. All fields are optional.
- Provide the shared object's runtime filename, including its version when needed. The linker records the parent directory as a runtime search path for consumers of that package. The directory must remain installed and resolve the object's ELF SONAME; copying the executable does not copy its dependencies. Each shared library must also be able to locate its own dependencies: the executable's `DT_RUNPATH` does not apply to indirect dependencies. Shared library directories cannot contain whitespace, `,`, `:` or `$`. For quotes and backslashes, use normal JSON escaping only; the importer handles linker argument quoting.

Run `./test/linux.sh` from the repository root. It builds a small SDK, checks invalid dependencies and the test-only boundary, and runs a copied executable with an empty environment and no Bazel runfiles. It also replaces a valid manifest in place and checks that Bazel rejects a file passed as an include directory.
