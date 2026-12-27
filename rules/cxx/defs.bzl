"""Target-local language modes for native rules_cc targets."""

_MSVC = Label("@rules_cc//cc/compiler:msvc-cl")

def cxx_mode(cc_rule, *, name, standard, **kwargs):
    """Select a C++ language mode using the target's configured compiler.

    Args:
        cc_rule: cc_binary, cc_library or cc_test.
        name: Target name.
        standard: 20 or 26. MSVC uses its latest draft mode for 26.
        **kwargs: Additional arguments for the selected rule.
    """
    if standard not in [20, 26]:
        fail("Expected C++ standard 20 or 26")
    unix = ["-std=c++%d" % standard]
    mode = select({
        Label("@rules_cc//cc/compiler:clang"): unix,
        Label("@rules_cc//cc/compiler:gcc"): unix,
        _MSVC: [
            "/std:c++latest" if standard == 26 else "/std:c++20",
            "/permissive-",
            "/Zc:__cplusplus",
            "/Zc:preprocessor",
        ],
    }, no_match_error = "cxx_mode requires compiler ID gcc, clang or msvc-cl")
    features = select({
        _MSVC: ["-default_cpp_std"],
        "//conditions:default": [],
    })
    cc_rule(
        name = name,
        cxxopts = mode + (kwargs.pop("cxxopts", None) or []),
        features = features + (kwargs.pop("features", None) or []),
        **kwargs
    )
