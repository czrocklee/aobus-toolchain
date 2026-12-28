#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source test/fixture.sh
checkout=$PWD
checks=$checkout/test/consumer
prepare consumer "$@"

compiler=$(command -v clang)
bzl() {
  local command=$1
  shift
  fixture_bazel "$command" \
    --lockfile_mode=error --repo_env="CC=$compiler" --repo_env=CLANG_INCLUDE_DIR \
    --repo_env=PATH --action_env=PATH "$@"
}

reject_plugin() {
  expect_failure "$1" bzl build "${@:2}" //:Probe
}

fixture_bazel fetch --configure --repo_env=CLANG_INCLUDE_DIR --repo_env=PATH \
  --repo_env="WINDOWS_LLVM_SDK=$work/missing"
# Ignoring dev dependencies also drops the fixture's archive override.
plain=(--ignore_dev_dependency --override_module="aobus_toolchain=$checkout")
fixture_bazel fetch --configure "${plain[@]}" \
  --repo_env="CLANG_INCLUDE_DIR=$work/missing" --repo_env="WINDOWS_LLVM_SDK=$work/missing"
expect_failure "No repository visible as '@local_llvm_sdk'" fixture_bazel build --nobuild "${plain[@]}" //:Probe
expect_failure "No repository visible as '@windows_llvm_sdk'" fixture_bazel build --nobuild "${plain[@]}" //:probe_tidy
# Configure fetch resolves extra extensions. Test normal builds against the checked-in lockfile.
cp "$checkout/MODULE.bazel.lock" MODULE.bazel.lock
printf 'Passed: configure fetch without LLVM and with both checker SDKs enabled.\n'

# Unlike the archive, a local override contains the development BUILD files.
fixture_bazel query --lockfile_mode=error --repo_env="CLANG_INCLUDE_DIR=$work/missing" \
  --override_module="aobus_toolchain=$checkout" 'deps(@aobus_toolchain//...)' >targets.log
grep -Fx '@aobus_toolchain//:sources' targets.log
fixture_bazel query \
  --lockfile_mode=error --repo_env="CLANG_INCLUDE_DIR=$work/missing" '@aobus_toolchain//...:*' >targets.log
grep -Fx '@aobus_toolchain//rules/llvm:defs.bzl' targets.log
bzl build --repo_env="CLANG_INCLUDE_DIR=$work/missing" --cxxopt=-DEXPECT_ASSERTIONS //...
./bazel-bin/app
bzl test -c opt --experimental_sibling_repository_layout --enable_runfiles=no \
  --strategy=TestRunner=local --cxxopt=-DEXPECT_MANIFEST \
  --repo_env="CC=$(command -v gcc)" --repo_env="CLANG_INCLUDE_DIR=$work/missing" \
  --test_output=errors //:app //:native
expect_failure 'cxx_mode requires compiler ID gcc, clang or msvc-cl' bzl build --nobuild \
  --repo_env=BAZEL_COMPILER=unknown //:app
printf 'Passed: native language modes, manifest runfiles and unsupported compiler rejection.\n'
expect_failure 'clang_tidy_host requires Windows x64 and MSVC' bzl build --nobuild //:probe_tidy
reject_plugin 'Missing clang-tidy headers' --repo_env="CLANG_INCLUDE_DIR=$work/missing"

mkdir -p "$work/wrong/clang/Basic" "$work/wrong/clang-tidy"
touch "$work/wrong/clang-tidy/ClangTidyCheck.h"
printf '#define CLANG_VERSION_STRING "0.0.0"\n' >"$work/wrong/clang/Basic/Version.inc"
mkdir "$work/bin"
version=$(llvm-config --version)
printf '#!/bin/sh\necho "Vendor LLVM version %s"\n' "$version" >"$work/bin/clang-tidy"
chmod +x "$work/bin/clang-tidy"
reject_plugin 'clang/Basic/Version.inc to match LLVM' \
  --repo_env="PATH=$work/bin:$PATH" --repo_env="CLANG_INCLUDE_DIR=$work/wrong"

printf '#!/bin/sh\necho "Vendor LLVM version %s0"\n' "$version" >"$work/bin/clang-tidy"
chmod 0644 "$work/bin/clang-tidy"
bzl build --nobuild --repo_env="PATH=$work/bin:$PATH" //:Probe
chmod 0755 "$work/bin/clang-tidy"
reject_plugin 'Expected matching LLVM 23 tools' --nobuild --repo_env="PATH=$work/bin:$PATH"

bzl run --features=no_copts_tokenization //:plugin_commands >compile_commands.json
python3 -I "$checks/check_commands.py" <compile_commands.json
# A consumer's header filter can expose the SDK guard forced into each compile.
clang-tidy -p . --config='{}' --header-filter='(^|/)abi\.h$' \
  --checks='-*,readability-avoid-unconditional-preprocessor-if' --warnings-as-errors='*' Probe.cpp

rtti=-frtti
eh=-fno-exceptions
abi=1
[[ $(llvm-config --has-rtti) == YES ]] && rtti=-fno-rtti
flags=$(llvm-config --cxxflags)
[[ $flags == *-fno-exceptions* ]] && eh=-fexceptions
[[ $flags == *-D_GLIBCXX_USE_CXX11_ABI=1* ]] && abi=0
reject_plugin 'Plugin RTTI does not match' \
  '--per_file_copt=Probe\.cpp$@'"$rtti,$eh,-UNDEBUG,-U_GLIBCXX_USE_CXX11_ABI,-D_GLIBCXX_USE_CXX11_ABI=$abi"
require_error 'The LLVM release SDK requires NDEBUG'
require_error 'Plugin exception handling does not match'
require_error 'Plugin libstdc++ ABI does not match'

touch abi.cpp
mkdir bits
printf '#undef _GLIBCXX_USE_CXX11_ABI\n#define _GLIBCXX_USE_CXX11_ABI %s\n' "$abi" >bits/c++config.h
printf '\nclang_tidy_plugin(name = "libAbi.so", srcs = ["abi.cpp", "bits/c++config.h"])\n' >>BUILD.bazel
expect_failure 'Plugin libstdc++ ABI does not match' bzl build --cxxopt=-I. //:libAbi.so

bzl build --features=no_copts_tokenization //:Probe
clang-tidy --load="$PWD/bazel-bin/libProbe.so" --config='{}' --checks='-*,consumer-probe' \
  --use-color=false app.cpp -- -std=c++20 2>&1 | python3 -I "$checks/check_probe.py" "$version"
printf 'Passed: archive consumer, SDK-free application, SDK and ABI rejection, plugin commands, plugin diagnostic.\n'

# A published checker owns its SDK but need not import rules_cc directly.
mkdir "$work/checker"
cp Probe.cpp "$work/checker/"
cat >"$work/checker/MODULE.bazel" <<'EOF'
module(name = "checker")
bazel_dep(name = "aobus_toolchain")
llvm_sdk = use_repo_rule("@aobus_toolchain//rules/llvm:repositories.bzl", "llvm_sdk")
llvm_sdk(name = "local_llvm_sdk")
EOF
cat >"$work/checker/BUILD.bazel" <<'EOF'
load("@aobus_toolchain//rules/llvm:defs.bzl", "clang_tidy_plugin")
clang_tidy_plugin(name = "Probe", srcs = ["Probe.cpp"], visibility = ["//visibility:public"])
EOF
cat >>MODULE.bazel <<'EOF'
bazel_dep(name = "checker")
local_path_override(module_name = "checker", path = "../checker")
EOF
bzl build --nobuild @checker//:Probe

mkdir internal
cat >internal/BUILD.bazel <<'EOF'
load("@aobus_toolchain//rules/private:source_tools.bzl", "single_file")
load("@aobus_toolchain//rules/analysis:compiles.bzl", "compile_targets")
load("@aobus_toolchain//rules/analysis:includes.bzl", "stdlib_includes")
load("@aobus_toolchain//rules/analysis:options.bzl", "clang_tidy_options")
load("@aobus_toolchain//rules/testing:coverage.bzl", "lcov_merger")
load("@aobus_toolchain//rules/llvm:sdk.bzl", "llvm_sdk")
load("@aobus_toolchain//rules/llvm:windows.bzl", "windows_llvm_sdk")
EOF
expect_failure 'source_tools.bzl is not visible for loading' bzl query --check_bzl_visibility //internal:all
require_error 'compiles.bzl is not visible for loading'
require_error 'includes.bzl is not visible for loading'
require_error 'options.bzl is not visible for loading'
require_error 'coverage.bzl is not visible for loading'
require_error 'sdk.bzl is not visible for loading'
require_error 'windows.bzl is not visible for loading'
printf 'Passed: internal Starlark loads rejected.\n'

printf '\ncxx_mode(cc_binary, name = "unsupported", standard = 99)\n' >>BUILD.bazel
expect_failure 'Expected C++ standard 20 or 26' bzl query //:unsupported
