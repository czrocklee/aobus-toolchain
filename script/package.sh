#!/usr/bin/env bash
set -euo pipefail

unset GZIP TAR_OPTIONS
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
archive=$stage/rules.tar
# The checkout's root targets depend on files outside the release.
: >"$stage/BUILD.bazel"
metadata=(--file="$archive" --format=gnu --mtime=@0 --owner=0 --group=0 --numeric-owner)
tar "${metadata[@]}" --mode=0644 --create MODULE.bazel -C "$stage" BUILD.bazel -C "$PWD" LICENSE \
  rules/analysis/{BUILD.bazel,compiles.bzl,database.py.in,defs.bzl,fixtures.bzl,includes.bzl,options.bzl} \
  rules/cxx/{BUILD.bazel,defs.bzl} \
  rules/format/{BUILD.bazel,.clang-format,defs.bzl,format.py.in,prettier.json,ruff.toml,tools.bzl} \
  rules/lint/{BUILD.bazel,defs.bzl,lint.py.in} \
  rules/linux/{BUILD.bazel,cxx.bzl,imports.bzl,profiles.bzl,sdk.bzl} \
  rules/llvm/{BUILD.bazel,ClangTidyMain.cpp,abi.bzl,abi.h.in,defs.bzl,repositories.bzl,sdk.bzl,windows.bzl,windows_abi.h} \
  rules/private/{BUILD.bazel,source_tools.bzl} \
  rules/testing/{BUILD.bazel,coverage.bzl,defs.bzl}
tar "${metadata[@]}" --mode=0755 --append rules/testing/python.sh
gzip -n <"$archive"
