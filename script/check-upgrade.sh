#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source test/reject.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
archive=$PWD/dist/aobus-rules.tar.gz
if [[ ! -f $archive.sha256 ]] || ! ./script/package.sh | cmp -s - "$archive"; then
  echo 'Missing or stale archive. Run ./script/check-archive.sh first.' >&2
  exit 1
fi
read -r digest _ <"$archive.sha256"
mkdir "$work/module"
tar -xzf "$archive" -C "$work/module"
printf '\n# Synthetic upgrade\n' >>"$work/module/MODULE.bazel"
tar -czf "$work/upgrade.tar.gz" -C "$work/module" --transform='s,^\./,,' .
read -r upgrade _ < <(sha256sum "$work/upgrade.tar.gz")
check=$PWD/script/check-archive.sh
(
  cd "$work"
  expect_failure 'SHA-256 mismatch' "$check" "$archive" "$upgrade"
  expect_failure 'Archive does not match this checkout' "$check" "$work/upgrade.tar.gz" "$upgrade"
)
python3 -B test/upgrade.py "$archive" "$digest" "$work/upgrade.tar.gz" "$upgrade"
