// SPDX-License-Identifier: MIT

#if __cplusplus != 202002L
#error "Expected C++20"
#endif

#if (!defined(__cpp_exceptions) && !defined(_CPPUNWIND)) || (defined(EXPECT_ASSERTIONS) && defined(NDEBUG))
#error "The application must not inherit the LLVM checker ABI"
#endif

#if defined(_MSC_VER) && defined(EXPECT_ASSERTIONS) && (!defined(_DEBUG) || !defined(_DLL))
#error "Expected the application's debug DLL runtime, not the checker's static release CRT"
#endif

namespace
{
  int probeInput()
  {
    return 0;
  }
} // namespace

int main()
{
  return probeInput();
}
