// SPDX-License-Identifier: MIT

#include "rules_cc/cc/runfiles/runfiles.h"

#if defined(EXPECT_MANIFEST) || defined(_WIN32)
#include <algorithm>
#endif
#include <fstream>
#include <iostream>
#include <memory>
#include <string>

#ifdef _WIN32
#if !defined(_MSC_VER) || defined(__clang__) || !defined(_M_X64)
#error "Expected native MSVC x64"
#endif
static_assert(__cplusplus == _MSVC_LANG && _MSVC_LANG > 202002L);
static_assert(_MSVC_TRADITIONAL == 0);
#else
static_assert(__cplusplus > 202302L);
#ifdef __APPLE__
static_assert(__clang_major__ == 23 && __clang_minor__ == 1 && __clang_patchlevel__ == 7);
static_assert(_LIBCPP_ABI_VERSION == 1);
#endif
#endif

int main(int argc, char* const* argv)
{
  using rules_cc::cc::runfiles::Runfiles;
  if (argc != 2)
  {
    std::cerr << "Expected one runfile argument, got " << argc - 1 << '\n';
    return 1;
  }
  std::string error;
  std::unique_ptr<Runfiles> const files{Runfiles::CreateForTest(&error)};
  if (!files)
  {
    std::cerr << "Cannot initialize runfiles: " << error << '\n';
    return 1;
  }
#if defined(EXPECT_MANIFEST) || defined(_WIN32)
  if (!std::ranges::any_of(files->EnvVars(),
                           [](auto const& entry)
                           { return entry.first == "RUNFILES_MANIFEST_FILE" && !entry.second.empty(); }))
  {
    std::cerr << "Expected runfiles to load a manifest\n";
    return 1;
  }
#endif
  auto const path = files->Rlocation(argv[1]);
  std::ifstream input{path};
  int value{};
  if (!(input >> value) || value != EXPECTED_SAMPLE)
  {
    std::cerr << "Bad runfile: " << argv[1] << " resolved to " << path << '\n';
    return 1;
  }
  return 0;
}
