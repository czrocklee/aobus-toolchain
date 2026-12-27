#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 && $# != 4 ]]; then
  echo "Usage: $0 WORK FIXTURE [ARCHIVE SHA256]" >&2
  exit 2
fi

work=$1
fixture=$2
mkdir "$work/root"
shopt -s nullglob
cp .bazelversion MODULE.bazel.lock test/"$fixture"/{BUILD.bazel,MODULE.bazel,*.cpp,*.json} "$work/root/"
if [[ $# == 2 ]]; then
  ./script/package.sh >"$work/rules.tar.gz"
else
  cp "$3" "$work/rules.tar.gz"
fi
sha=$(sha256sum <"$work/rules.tar.gz" | cut -d' ' -f1)
if [[ $# == 4 && $sha != "$4" ]]; then
  echo "SHA-256 mismatch: $3" >&2
  exit 1
fi
printf '\narchive_override(module_name = "aobus_toolchain", urls = ["file://%s/rules.tar.gz"], sha256 = "%s")\n' \
  "$work" "$sha" >>"$work/root/MODULE.bazel"
