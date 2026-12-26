#!/usr/bin/env bash
set -euo pipefail

sdk=$1
mkdir -p "$sdk"/{include,lib}
compiler=$(command -v "${CC:-cc}")
printf 'int value(void) { return 42; }\n' |
  "$compiler" -x c -fPIC -shared -Wl,-soname,libprobe.so.2 -o "$sdk/lib/libprobe.so.2" -
printf 'extern int value(void); int probe(void) { return value(); }\n' |
  "$compiler" -x c -fPIC -c -o probe.o -
ar rcs "$sdk/lib/libapi.a" probe.o
printf 'extern "C" int probe(void);\nstatic int unused_sdk_helper() { return 1; }\n' >"$sdk/include/probe.h"
cat >"$sdk/sdk.json" <<EOF
{
  "api": {"includes": ["$sdk/include"], "static": ["$sdk/lib/libapi.a"], "deps": ["runtime"]},
  "runtime": {
    "shared": ["$sdk/lib/libprobe.so.2"],
    "defines": ["EXPECTED_VALUE=42", "SDK_NAME=\"SDK \$(COMPILATION_MODE)\""]
  },
  "test_support": {"testonly": true, "deps": ["api"]}
}
EOF
