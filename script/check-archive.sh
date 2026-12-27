#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} == --require-dual-llvm ]]; then
  shift
  : "${ALT_LLVM_CONFIG:?Use nix-shell --pure test/llvm.nix}" \
    "${ALT_CLANG_TIDY:?Use nix-shell --pure test/llvm.nix}" \
    "${ALT_CLANG_INCLUDE_DIR:?Use nix-shell --pure test/llvm.nix}"
fi

if [[ $# == 2 ]]; then
  archive=$(realpath "$1")
  expected=$2
  if [[ $(sha256sum <"$archive" | cut -d' ' -f1) != "$expected" ]]; then
    echo "SHA-256 mismatch: $archive" >&2
    exit 1
  fi
elif [[ $# != 0 ]]; then
  echo "Usage: $0 [--require-dual-llvm] [ARCHIVE SHA256]" >&2
  exit 2
fi

cd "$(dirname "$0")/.."
if [[ $# == 0 ]]; then
  mkdir -p dist
  stage=$(mktemp -d "$PWD/dist/.archive.XXXXXXXX")
  trap 'rm -rf "$stage"' EXIT
  name=aobus-rules.tar.gz
  archive=$stage/$name
  ./script/package.sh >"$archive"
  (cd "$stage" && sha256sum "$name" >"$name.sha256")
  read -r expected _ <"$archive.sha256"
fi

if ! ./script/package.sh | cmp -s - "$archive"; then
  echo "Archive does not match this checkout: $archive" >&2
  exit 1
fi
# Linux consumers never compile the Windows host.
for file in LICENSE rules/llvm/ClangTidyMain.cpp rules/llvm/windows_abi.h; do
  tar -xOzf "$archive" "$file" | cmp - "$file"
done
tar -xOzf "$archive" BUILD.bazel | cmp - /dev/null

python3 test/format.py "$archive" "$expected"
python3 test/lint.py "$archive" "$expected"
CC=gcc ./test/linux.sh "$archive" "$expected"
CC=clang ./test/linux.sh "$archive" "$expected"
python3 test/suite.py "$archive" "$expected"
./test/profiles.sh "$archive" "$expected"
./test/consumer.sh "$archive" "$expected"
python3 test/analysis.py "$archive" "$expected"

if [[ $# == 0 ]]; then
  target=$PWD/dist/$name
  if [[ -e $target ]]; then
    ln "$target" "$stage/previous"
  fi
  trap '' HUP INT TERM
  mv -fT "$archive" "$target"
  if ! mv -fT "$archive.sha256" "$target.sha256"; then
    if [[ -e $stage/previous ]]; then
      mv -fT "$stage/previous" "$target"
    else
      rm -f "$target"
    fi
    exit 1
  fi
  archive=$target
fi
printf 'Verified %s  %s\n' "$expected" "$archive"
