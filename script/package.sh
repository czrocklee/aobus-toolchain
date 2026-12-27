#!/usr/bin/env bash
set -euo pipefail

unset GZIP TAR_OPTIONS
cd "$(dirname "$0")/.."
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
metadata=(--file="$archive" --format=gnu --mtime=@0 --owner=0 --group=0 --numeric-owner)
tar "${metadata[@]}" --mode=0644 --create MODULE.bazel BUILD.bazel LICENSE \
  rules/analysis/{BUILD.bazel,compiles.bzl,database.py.in,defs.bzl,strict.yaml} \
  rules/format/{BUILD.bazel,.clang-format,defs.bzl,format.py.in,prettier.json,ruff.toml,tools.bzl} \
  rules/lint/{BUILD.bazel,defs.bzl,lint.py.in} \
  rules/linux/{BUILD.bazel,cxx.bzl,imports.bzl,profiles.bzl,sdk.bzl} \
  rules/llvm/{BUILD.bazel,abi.bzl,abi.h.in,defs.bzl,sdk.bzl} \
  rules/private/{BUILD.bazel,source_tools.bzl} \
  rules/testing/{BUILD.bazel,coverage.bzl,defs.bzl}
tar "${metadata[@]}" --mode=0755 --append rules/testing/python.sh
gzip -n <"$archive"
