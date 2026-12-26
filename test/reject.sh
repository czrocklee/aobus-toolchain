#!/usr/bin/env bash

require_error() {
  if ! grep -Fq -- "$1" rejected.log; then
    echo "Expected: $1" >&2
    tail -n 40 rejected.log >&2
    exit 1
  fi
}

expect_failure() {
  if "${@:2}" >rejected.log 2>&1; then
    echo "Command succeeded despite expected failure: $1" >&2
    tail -n 40 rejected.log >&2
    exit 1
  fi
  require_error "$1"
}
