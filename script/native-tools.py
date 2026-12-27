import argparse
import hashlib
import platform
import shutil
import subprocess
import tempfile
import urllib.request
from pathlib import Path

MAC_LLVM = "https://github.com/czrocklee/Aobus/releases/download/macos-llvm-23.1.7-1"
WINDOWS_LLVM = (
    "https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.3/"
    "clang%2Bllvm-23.1.3-x86_64-pc-windows-msvc.tar.xz"
)
BAZEL_SHA256 = {
    "macos-x86_64": "14c9bcb01303b38192e0e2895051c1bcf19bf89d7e416f5aeeeb48b6b624cfbf",
    "macos-arm64": "dd466352a3e4d3581b8898740ee1ff208866ccbe25f8d367c5dcb950219587e6",
    "windows-x86_64": "5fc2f2805b8c697a54732558576938d06bab63aa0f9b6610cc01d2cae0388705",
}
LLVM_SHA256 = {
    "macos-x86_64": "9e67067c441ebb40420c5e6b6fd0a2242f644189920d53b16e4f92b9665232bb",
    "macos-arm64": "9fd5d6f3b6457c94b8b89bb77093d36e9139252ae8a8c48a00c5ab24df89cb4d",
    "windows-x86_64": "9ee6a2192fbb30c776415af529927f76ca6b5d1d55699bb1315f9878e610b5b8",
}


def download(url, sha256, path):
    print(f"Downloading {url}", flush=True)
    digest = hashlib.sha256()
    with urllib.request.urlopen(url, timeout=120) as response, path.open("xb") as out:
        while chunk := response.read(1024 * 1024):
            digest.update(chunk)
            out.write(chunk)
    if digest.hexdigest() != sha256:
        path.unlink()
        raise SystemExit(f"SHA-256 mismatch for {url}")


def build_static(output, url, sha256, source, target, library, *options):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        archive = root / "source.tar.gz"
        download(url, sha256, archive)
        # zstd's CLI tests contain symlinks that can require Windows privileges.
        subprocess.run(
            ["tar", "-xf", archive.name, "--exclude=*/tests/cli-tests"],
            cwd=root,
            check=True,
        )
        subprocess.run(
            [
                "cmake",
                "-S",
                source,
                "-B",
                "build",
                "-A",
                "x64",
                "-DCMAKE_POLICY_DEFAULT_CMP0091=NEW",
                "-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded",
                *options,
            ],
            cwd=root,
            check=True,
        )
        subprocess.run(
            ["cmake", "--build", "build", "--config", "Release", "--target", target],
            cwd=root,
            check=True,
        )
        shutil.copyfile(root / "build" / library, output)


def build_compression(dest):
    dest.mkdir()
    build_static(
        dest / "zlib.lib",
        "https://github.com/madler/zlib/releases/download/v1.3.2/zlib-1.3.2.tar.gz",
        "bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16",
        "zlib-1.3.2",
        "zlibstatic",
        "Release/zs.lib",
        "-DZLIB_BUILD_SHARED=OFF",
        "-DZLIB_BUILD_TESTING=OFF",
    )
    build_static(
        dest / "zstd.lib",
        "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz",
        "eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3",
        "zstd-1.5.7/build/cmake",
        "libzstd_static",
        "lib/Release/zstd_static.lib",
        "-DZSTD_USE_STATIC_RUNTIME=ON",
        "-DZSTD_BUILD_SHARED=OFF",
        "-DZSTD_BUILD_PROGRAMS=OFF",
        "-DZSTD_BUILD_TESTS=OFF",
    )


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("target", choices=BAZEL_SHA256)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    system = platform.system().lower().replace("darwin", "macos")
    arch = platform.machine().lower().replace("amd64", "x86_64")
    host = f"{system}-{arch}"
    if host != args.target:
        parser.error(f"expected {args.target}, running on {host}")
    if system == "macos":
        translated = subprocess.check_output(
            ["sysctl", "-in", "sysctl.proc_translated"]
        )
        if translated.strip() == b"1":
            parser.error("run with a native Python interpreter, not Rosetta")

    if system == "windows" and not shutil.which("cmake"):
        parser.error("cmake must be available on PATH")

    dest = args.destination
    dest.mkdir(parents=True, exist_ok=True)
    if any(dest.iterdir()):
        parser.error(f"destination must be empty: {dest}")

    suffix = ".exe" if system == "windows" else ""
    bazel = dest / f"bazel{suffix}"
    version = (Path(__file__).parents[1] / ".bazelversion").read_text().strip()
    bazel_url = (
        f"https://github.com/bazelbuild/bazel/releases/download/{version}/"
        f"bazel-{version}-{host.replace('macos', 'darwin')}{suffix}"
    )
    download(bazel_url, BAZEL_SHA256[host], bazel)
    bazel.chmod(0o755)

    llvm_url = (
        WINDOWS_LLVM
        if system == "windows"
        else f"{MAC_LLVM}/llvm-23.1.7-{arch}-apple-darwin.tar.xz"
    )
    archive = dest / "llvm.tar.xz"
    download(llvm_url, LLVM_SHA256[host], archive)
    (dest / "llvm").mkdir()
    subprocess.run(
        ["tar", "-xf", archive.name, "--strip-components=1", "-C", "llvm"],
        cwd=dest,
        check=True,
    )
    archive.unlink()
    tidy = dest / "llvm" / "bin" / f"clang-tidy{suffix}"
    if not tidy.is_file():
        raise SystemExit(f"missing LLVM tool: {tidy}")
    if system == "windows":
        build_compression(dest / "compression")


if __name__ == "__main__":
    main()
