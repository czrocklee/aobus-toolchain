"""Native targets for the repository-relative inputs of linux_sdk."""

load("@rules_cc//cc:cc_import.bzl", "cc_import")
load("@rules_cc//cc:cc_library.bzl", "cc_library")

def _literal_arg(value):
    # rules_cc expands Make variables before tokenizing each attribute as shell words.
    return "'" + value.replace("$", "$$").replace("'", "'\\''") + "'"

def _headers(name, roots):
    hdrs = []
    for index, root in enumerate(roots):
        subpackages = native.subpackages(include = [root + "/**"], allow_empty = True)
        if subpackages:
            relative = subpackages[0][len(root) + 1:] or "."
            fail("SDK %s.includes[%d]: BUILD or BUILD.bazel in '%s' creates a package boundary that hides headers" % (name, index, relative))
        hdrs.extend(native.glob([root + "/**"], allow_empty = False))
    return hdrs

# The generated BUILD file takes target names from the manifest keys.
# buildifier: disable=unnamed-macro
def sdk_targets(packages):
    """Declare one public C++ interface per package.

    Args:
        packages: Validated package graph projected by linux_sdk.
    """
    for name, spec in packages.items():
        testonly = spec.get("testonly", False)
        deps = []
        for kind in ["static", "shared"]:
            for index, path in enumerate(spec[kind]):
                target = "_%s_%s_%d" % (name, kind, index)
                cc_import(
                    name = target,
                    testonly = testonly,
                    visibility = ["//visibility:private"],
                    **{kind + "_library": path}
                )
                deps.append(":" + target)
        cc_library(
            name = name,
            testonly = testonly,
            hdrs = _headers(name, spec["includes"]),
            defines = [_literal_arg(value) for value in spec.get("defines", [])],
            features = ["system_include_paths"],
            includes = spec["includes"],
            linkopts = [_literal_arg(value) for value in spec["linkopts"]],
            visibility = ["//visibility:public"],
            deps = deps + [":" + dep for dep in spec.get("deps", [])],
        )
