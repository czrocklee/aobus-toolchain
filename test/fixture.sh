#!/usr/bin/env bash
set -euo pipefail

source test/reject.sh

fixture_bazel() {
  bazel --ignore_all_rc_files --max_idle_secs=60 --output_base="$work/output" "$@"
}

cleanup() {
  if [[ -d $work/output ]]; then
    fixture_bazel shutdown || echo 'Warning: Bazel shutdown failed' >&2
  fi
  rm -rf "$work"
}

prepare() {
  work=$(mktemp -d)
  trap cleanup EXIT
  bash test/prepare.sh "$work" "$@"
  cd "$work/root"
}
