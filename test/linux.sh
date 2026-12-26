#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source test/reject.sh
rules=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/installed"
bash test/prepare.sh "$work" linux "$@"
cd "$work/root"

compiler=$(command -v "${CC:-cc}")
run() {
  local command=$1
  shift
  bazel --batch --ignore_all_rc_files --output_base="$work/output" "$command" \
    --lockfile_mode=error --repo_env="CC=$compiler" \
    --repo_env="NATIVE_SDK=$work/sdk.json" --repo_env=CLANG_INCLUDE_DIR=/missing \
    --repo_env=PATH --action_env=PATH "$@"
}

reject_sdk() {
  printf '%s\n' "$1" >"$work/sdk.json"
  expect_failure "$2" run build //:app
}

reject_sdk '{"api":{"deps":["absent"]}}' 'Unknown SDK dependency absent of api'

(cd "$work" && bash "$rules/test/linux/make-sdk.sh" "$work")
# Bazel runfiles can mask a misquoted runtime path. Move the only installed copy.
python3 - "$work/sdk.json" <<'PY'
import json
import sys
from pathlib import Path

manifest = Path(sys.argv[1])
sdk = json.loads(manifest.read_text())
lib = Path(sdk["runtime"]["shared"][0])
runtime = lib.parent / r'''lib'single'"double"\backslash'''
runtime.mkdir()
sdk["runtime"]["shared"] = [str(lib.rename(runtime / lib.name))]
sdk["api"]["linkopts"] = ["-Wl,-rpath,$ORIGIN/SDK's lib/$(COMPILATION_MODE)"]
manifest.write_text(json.dumps(sdk))
PY
run test --test_output=errors //...
readelf -d bazel-bin/app >dynamic.log
grep -Fq "\$ORIGIN/SDK's lib/\$(COMPILATION_MODE)" dynamic.log
cp bazel-bin/app "$work/installed/"
expect_failure 'testonly' run build //:misuse
mkdir -p "$work/include/lib/detail"
touch "$work/include/lib/detail/"{BUILD.bazel,hidden.h}
expect_failure "SDK api.includes[0]: BUILD or BUILD.bazel in 'lib/detail'" run build //:app
# Reuse the successful build's manifest path, but pass a file as an include root.
reject_sdk "{\"api\":{\"includes\":[\"$work/include/probe.h\"]}}" 'Missing or invalid includes input for api'
mv "$work/output" "$work/offline"
(cd "$work/installed" && env -i ./app)
printf 'Passed: SDK graph, static and shared linking, installed runtime, test-only boundary, manifest reload.\n'
