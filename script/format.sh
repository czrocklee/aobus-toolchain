#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ $# == 0 ]]; then
  flags=(-i)
elif [[ $# == 1 && $1 == --check ]]; then
  flags=(--dry-run --Werror)
else
  echo "Usage: $0 [--check]" >&2
  exit 2
fi
exec clang-format --style="file:$PWD/.clang-format" "${flags[@]}" test/*/*.cpp test/*/*.h
