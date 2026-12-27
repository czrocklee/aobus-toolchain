"""The LLVM clang-tidy baseline and consumer-defined extensions."""

visibility("private")

_CHECKS = [
    "-*",
    "bugprone-*",
    "performance-*",
    "cppcoreguidelines-*",
    "misc-*",
    "modernize-*",
    "readability-*",
    "portability-*",
    "objc-avoid-nserror-init",
    "objc-dealloc-in-category",
    "objc-forbidden-subclassing",
    "objc-missing-hash",
    "objc-nsinvocation-argument-lifetime",
    "objc-property-declaration",
    "objc-super-self",
    "google-objc-avoid-throwing-exception",
    "google-build-namespaces",
    "google-readability-casting",
    "google-readability-namespace-comments",
    "-bugprone-easily-swappable-parameters",
    "-bugprone-derived-method-shadowing-base-method",
    "-bugprone-exception-escape",
    "-bugprone-throwing-static-initialization",
    "-cppcoreguidelines-avoid-magic-numbers",
    "-cppcoreguidelines-avoid-const-or-ref-data-members",
    "-cppcoreguidelines-pro-bounds-avoid-unchecked-container-access",
    "-cppcoreguidelines-pro-bounds-constant-array-index",
    "-cppcoreguidelines-pro-bounds-pointer-arithmetic",
    "-misc-no-recursion",
    "-misc-multiple-inheritance",
    "-misc-non-private-member-variables-in-classes",
    "-modernize-use-trailing-return-type",
    "-modernize-use-nodiscard",
    "-modernize-use-auto",
    "-performance-unnecessary-value-param",
    "-performance-move-const-arg",
    "-readability-redundant-member-init",
    "-readability-convert-member-functions-to-static",
    "-portability-avoid-pragma-once",
    "-bugprone-signed-bitwise",
    "-clang-diagnostic-*",
]

DEFAULT_CHECK_OPTIONS = {
    "readability-identifier-length.MinimumVariableNameLength": "2",
    "readability-identifier-length.MinimumParameterNameLength": "2",
    "readability-identifier-length.IgnoredVariableNames": "^[_]([^_].*)?$",
    "readability-identifier-length.IgnoredBindingNames": "^[_]$",
    "readability-identifier-naming.ClassCase": "CamelCase",
    "readability-identifier-naming.StructCase": "CamelCase",
    "readability-identifier-naming.EnumCase": "CamelCase",
    "readability-identifier-naming.ScopedEnumConstantCase": "CamelCase",
    "readability-identifier-naming.ConstexprVariableCase": "CamelCase",
    "readability-identifier-naming.ConstexprVariablePrefix": "k",
    "readability-identifier-naming.ClassConstantCase": "CamelCase",
    "readability-identifier-naming.ClassConstantPrefix": "k",
    "readability-identifier-naming.GlobalConstantCase": "CamelCase",
    "readability-identifier-naming.GlobalConstantPrefix": "k",
    "readability-identifier-naming.StaticConstantCase": "CamelCase",
    "readability-identifier-naming.StaticConstantPrefix": "k",
    "readability-identifier-naming.ConceptCase": "CamelCase",
    "readability-identifier-naming.FunctionCase": "camelBack",
    "readability-identifier-naming.MethodCase": "camelBack",
    "readability-identifier-naming.MethodIgnoredRegexp": "^(property_.*|signal_.*|vfunc_.*|on_.*|GetAt|Size|IndexOf|GetMany|First|Current|HasCurrent|MoveNext|GetXamlType|GetXmlnsDefinitions)$",
    "readability-identifier-naming.PublicMemberCase": "camelBack",
    "readability-identifier-naming.ProtectedMemberCase": "camelBack",
    "readability-identifier-naming.ProtectedMemberPrefix": "_",
    "readability-identifier-naming.PrivateMemberCase": "camelBack",
    "readability-identifier-naming.PrivateMemberPrefix": "_",
    "readability-identifier-naming.ParameterCase": "camelBack",
    "readability-identifier-naming.LocalVariableCase": "camelBack",
    "readability-identifier-naming.TypeAliasCase": "CamelCase",
    "readability-identifier-naming.TypeAliasIgnoredRegexp": "^(difference_type|value_type|pointer|reference|iterator_category|operand|operation|is_transparent)$",
    "readability-magic-numbers.IgnorePowersOf2IntegerValues": "false",
    "readability-magic-numbers.IgnoredIntegerValues": "0;1;2;3;4;8;8U;16;16U;24;32;32U;64;64U;60;100;1000;1000U",
    "readability-qualified-auto.AllowedTypes": "std::array<.*>::(const_)?iterator;std::string_view::(const_)?iterator;.*::iterator;.*Iterator",
    "readability-function-cognitive-complexity.Threshold": "30",
    "readability-function-cognitive-complexity.IgnoreMacros": "true",
    "readability-simplify-boolean-expr.IgnoreMacros": "true",
    "cppcoreguidelines-macro-usage.AllowedRegexp": "^DEBUG_|^[A-Z_]+_LOG_[A-Z_]+$|^AO_(EXPECTS|ENSURES|INVARIANT|FATAL|RT_INVARIANT)$",
    "misc-use-internal-linkage.AnalyzeTypes": "false",
    "misc-const-correctness.AllowedTypes": "std::stop_source;std::unique_ptr",
    "readability-trailing-comma.SingleLineCommaPolicy": "Ignore",
    "bugprone-suspicious-include.IgnoredRegex": ".*\\.g\\.cpp$",
    "misc-include-cleaner.IgnoreHeaders": ".*yaml-cpp.*;.*ryml.*;.*c4[/\\\\].*;.*boost[/\\\\]asio[/\\\\].*;.*boost[/\\\\]interprocess[/\\\\].*;.*boost[/\\\\]process[/\\\\]v2[/\\\\]process\\.hpp$;.*boost[/\\\\]system[/\\\\].*;.*boost[/\\\\]unordered[/\\\\].*;.*boost[/\\\\]pfr.*;.*[/\\\\]flat_(set|map);.*[/\\\\]errno\\.h$;.*glib.*;.*Windows Kits.*;.*windows\\.h;.*[/\\\\]pch\\.h;.*[/\\\\]winrt[/\\\\].*;.*ao[/\\\\]async[/\\\\]detail[/\\\\]BoostAsioTsanPrelude\\.h$;.*ao[/\\\\]utility[/\\\\]StrongTypeFormatter\\.h$;.*sys[/\\\\]_types[/\\\\]_pid_t\\.h$;.*sys[/\\\\]_types[/\\\\]_sigset_t\\.h$;.*sys[/\\\\]fcntl\\.h$;.*sys[/\\\\]signal\\.h$;.*\\.g\\.h",
}

ClangTidyOptionsInfo = provider(
    doc = "A generated baseline compatible with per-file profiles and header filtering.",
    fields = {"config": "The strict configuration file, before per-file adjustments."},
)

def _options_impl(ctx):
    output = ctx.actions.declare_file(ctx.label.name + ".json")
    config = {
        "Checks": ",".join(_CHECKS + ctx.attr.checks),
        "WarningsAsErrors": ctx.attr.warnings_as_errors,
        "HeaderFilterRegex": ".*",
        "ExcludeHeaderFilterRegex": "^([.]/)?(bazel-out/[^/]+/bin/)?external/",
        "CheckOptions": ctx.attr.check_options,
    }
    ctx.actions.write(output, json.encode_indent(config) + "\n")
    return [DefaultInfo(files = depset([output])), ClangTidyOptionsInfo(config = output)]

_options = rule(
    implementation = _options_impl,
    attrs = {
        "check_options": attr.string_dict(),
        "checks": attr.string_list(),
        "warnings_as_errors": attr.string(default = "*"),
    },
)

def clang_tidy_options(name, checks = None, check_options = None, **kwargs):
    """Extend the LLVM baseline and write a standalone clang-tidy configuration.

    Args:
        name: Options target. Its output is <name>.json.
        checks: Ordered globs appended before profile adjustments and extra_checks.
        check_options: String overrides for CheckOptions. None removes an inherited key.
        **kwargs: warnings_as_errors (default "*") and common rule attributes.
    """
    merged = DEFAULT_CHECK_OPTIONS | (check_options or {})
    _options(
        name = name,
        checks = checks,
        check_options = {key: value for key, value in merged.items() if value != None},
        **kwargs
    )
