#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source test/reject.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash test/prepare.sh "$work" profiles "$@"
cd "$work/root"

build() {
  bazel --batch --ignore_all_rc_files --output_base="$work/output" build \
    --lockfile_mode=error --repo_env="CC=$compiler" --repo_env="AR=$archiver" \
    --repo_env=PATH --action_env=PATH --features=-supports_start_end_lib "$@"
}

check() {
  local mode=$1 profile=$2 expected=$3 symbols=$4
  shift 4
  if ! build -c "$mode" --//:profile="$profile" "$@" //:app >build.log 2>&1; then
    tail -n 40 build.log >&2
    exit 1
  fi
  local result
  result=$(./bazel-bin/app)
  if [[ $result != "$expected" ]]; then
    echo "$profile: expected '$expected', got '$result'" >&2
    exit 1
  fi
  readelf -WS bazel-bin/app >sections.log
  if [[ $(grep -c ' \.debug_info ' sections.log) != "$symbols" ]]; then
    echo "$profile: unexpected debug sections" >&2
    exit 1
  fi
  echo "Passed: $compiler -c $mode $profile"
}

reject() {
  expect_failure "$1" build "${@:2}"
}

for family in gcc clang; do
  compiler=$(command -v "$family")
  if [[ $family == gcc ]]; then
    archiver=$(command -v gcc-ar)
  else
    archiver=$(command -v llvm-ar)
  fi
  check fastbuild default 'unoptimized assertions' 0
  check dbg default 'unoptimized assertions' 1 --copt=-O2
  check opt relwithdebinfo 'optimized release' 1
  check opt default 'optimized release' 0
  nm -C bazel-bin/app >symbols.log
  grep -Fq ' T answer(int)' symbols.log
  check opt lto 'optimized release' 0
  nm -C bazel-bin/app >symbols.log
  grep -Eq '/libcore(\.pic)?\.a$' bazel-bin/app-0.params
  if grep -Fq 'answer(int)' symbols.log; then
    echo 'LTO did not inline the call across the archive boundary' >&2
    exit 1
  fi
  for sanitizer in asan ubsan asan-ubsan tsan; do
    check dbg "$sanitizer" 'optimized assertions' 1 --linkopt=-fuse-ld=bfd
    nm -u bazel-bin/libcore*.a >instrumentation.log
    if [[ $sanitizer == *asan* ]]; then
      grep -Fq ' U __asan_init' instrumentation.log
    fi
    if [[ $sanitizer == *ubsan* ]]; then
      grep -Fq ' U __ubsan_handle_mul_overflow_abort' instrumentation.log
    fi
    if [[ $sanitizer == tsan ]]; then
      grep -Fq ' U __tsan_read4' instrumentation.log
    fi
  done
  build -c dbg --//:profile=asan //:as_tool
  grep -Fxq 'optimized release' bazel-bin/tool_mode.txt
  reject "Expected $family major version in [1]" --features=no_copts_tokenization //:wrong_compiler
  build --features=no_copts_tokenization //:profile_test
done

compiler=$(command -v clang)
archiver=$(command -v llvm-ar)
reject 'asan requires -c dbg' -c opt --//:profile=asan //:app
reject 'lto requires -c opt' -c dbg --//:profile=lto //:app
reject 'relwithdebinfo requires -c opt' -c dbg --//:profile=relwithdebinfo //:app
reject 'Run sanitizers and coverage separately' -c dbg --collect_code_coverage --//:profile=asan //:app
build -c opt --define=bazel_full_lto=1 //:app //:thin_lto
reject 'Driver LTO cannot be combined' -c opt --collect_code_coverage --//:profile=lto //:core
reject 'Driver LTO cannot be combined' -c opt --features=thin_lto --//:profile=lto //:core
reject 'Driver LTO cannot be combined' -c opt --//:profile=lto //:thin_lto
reject 'Driver LTO cannot be combined' -c opt --//:profile=lto --define=bazel_full_lto=1 //:app
reject 'Unknown Linux profile' --//:profile=typo //:app

for feature in thin_lto full_lto; do
  mkdir "$feature"
  echo 'int value = 42;' >"$feature/value.cpp"
  cat >"$feature/BUILD.bazel" <<EOF
load("@aobus_toolchain//rules/linux:profiles.bzl", "profiled")
load("@rules_cc//cc:cc_library.bzl", "cc_library")

package(features = ["$feature"])

profiled(
    cc_library,
    name = "inherited",
    srcs = ["value.cpp"],
    linkstatic = True,
    profile = "//:profile",
)

profiled(
    cc_library,
    name = "disabled",
    srcs = ["value.cpp"],
    features = ["-$feature"],
    linkstatic = True,
    profile = "//:profile",
)
EOF
  reject 'Driver LTO cannot be combined' -c opt --//:profile=lto "//$feature:inherited"
  # The shared profile still sees the command-line feature, but the consumer disables it.
  build -c opt --//:profile=lto --features="$feature" "//$feature:disabled"
done
build -c opt --//:profile=lto --features=-thin_lto --features=-full_lto //thin_lto:inherited //full_lto:inherited
