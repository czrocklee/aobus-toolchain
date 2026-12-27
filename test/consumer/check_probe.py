"""Match one probe diagnostic against the expected SDK and host versions."""

import sys


def check_probe(log, version, message="consumer probe matched"):
    warnings = [line for line in log.splitlines() if "[consumer-probe]" in line]
    assert len(warnings) == 1, log
    prefix = f"{message} (LLVM {version}, Clang {version}, host "
    _, found, host = warnings[0].partition(f"warning: {prefix}")
    assert found and host.endswith(") [consumer-probe]"), log
    host = host.removesuffix(") [consumer-probe]")
    assert f" version {version} " in f" {host} ", log
    return f"{prefix}{host})"


if __name__ == "__main__":
    log = sys.stdin.read()
    assert log.count("warning:") == 1, log
    check_probe(log, sys.argv[1])
