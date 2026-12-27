"""Compare the checkout's actual Bazel tool inputs with the Git file list."""

import json
import subprocess
import sys
from pathlib import Path

CHECKOUT = Path(__file__).resolve(strict=True).parents[1]

# Repository metadata, tool configurations, and literal process-test data.
EXEMPT = {
    ".bazelignore",
    ".bazelrc",
    ".bazelversion",
    ".clang-format",
    ".gitignore",
    "LICENSE",
    "MODULE.bazel.lock",
    "test/suite/input.txt",
}


def manifest(name):
    return json.loads(Path(name).read_bytes())


def check(label, expected, actual):
    if missing := expected - actual:
        sys.exit(f"{label}: missing sources: {sorted(missing)}")
    if extra := actual - expected:
        sys.exit(f"{label}: unexpected sources: {sorted(extra)}")


def check_linter(name, expected):
    target = "lint_sources_" + name
    check("//:" + target, expected, set(manifest(target + ".lint-manifest")["files"]))


def git_files(*options):
    files = subprocess.check_output(["git", "ls-files", "-z", *options], cwd=CHECKOUT)
    return set(files.decode().split("\0")) - {""}


def main():
    style = CHECKOUT / ".clang-format"
    bundled = Path("rules/format/.clang-format")
    if not style.is_symlink() or style.readlink() != bundled or not style.is_file():
        sys.exit(f"Expected .clang-format to be a symlink to {bundled}")

    sources = git_files("--cached", "--others", "--exclude-standard")
    # Unstaged deletions are still in the index but absent from Bazel globs.
    sources -= git_files("--deleted") | EXEMPT
    jobs = manifest("format.format-manifest")
    formatted = {name for job in jobs.values() for name in job["files"]}
    check("//:format", sources, formatted)
    for tool, job in jobs.items():
        target = "format_check_" + tool.replace("-", "_")
        inputs = manifest(target + ".format-manifest")[tool]
        check("//:" + target, set(job["files"]), set(inputs["files"]))

    for linter, formatter in [
        ("buildifier", "buildifier"),
        ("deadnix", "alejandra"),
        ("statix", "alejandra"),
        ("ruff", "ruff"),
        ("shellcheck", "shfmt"),
        ("taplo", "taplo"),
    ]:
        check_linter(linter, set(jobs[formatter]["files"]))
    check_linter(
        "markdownlint",
        {name for name in sources if name.endswith((".md", ".markdown"))},
    )
    workflows = {
        name
        for name in sources
        if Path(name).parent == Path(".github/workflows")
        and name.endswith((".yml", ".yaml"))
    }
    check_linter("actionlint", workflows)
    tidy = manifest("source_manifests.json")
    cpp = set(jobs["clang-format"]["files"]) - {"rules/llvm/abi.h.in"}
    check("//:lint_cpp", cpp, set(tidy))
    print(
        f"Verified source coverage for {len(sources)} files ({len(tidy)} clang-tidy inputs)."
    )


if __name__ == "__main__":
    main()
