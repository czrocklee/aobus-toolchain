"""Optional repositories for consumers that build or run clang-tidy checks."""

load(":sdk.bzl", _llvm_sdk = "llvm_sdk")
load(":windows.bzl", _windows_llvm_sdk = "windows_llvm_sdk")

llvm_sdk = _llvm_sdk
windows_llvm_sdk = _windows_llvm_sdk
