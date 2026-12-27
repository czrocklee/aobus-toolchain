#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
actionlint .github/workflows/*.yml
shellcheck script/*.sh rules/*/*.sh test/*.sh test/*/*.sh
buildifier -mode=check -lint=warn BUILD.bazel MODULE.bazel rules/*/{BUILD.bazel,*.bzl} test/*/{BUILD,MODULE}.bazel test/*/*.bzl
./script/format.sh --check
ruff check --isolated --no-cache --per-file-ignores='*.in:EXE001' test/*.py test/*/*.py rules/*/*.py.in
ruff format --isolated --no-cache --check test/*.py test/*/*.py rules/*/*.py.in
alejandra --check shell.nix nix/*.nix test/*.nix
prettier --check README.md .github/workflows/*.yml PLAN.md RELEASING.md nix/*.md rules/*/*.md rules/format/prettier.json
