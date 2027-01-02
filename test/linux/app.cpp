// SPDX-License-Identifier: MIT

#include <probe.h>

#include <string_view>

static_assert(__cplusplus > 202302L);
static_assert(std::string_view{SDK_NAME} == "SDK $(COMPILATION_MODE)");

#if !defined(__cpp_exceptions) || !defined(__cpp_rtti)
#error "Selecting C++26 must not impose the LLVM plugin ABI"
#endif

int main()
{
  return probe() == EXPECTED_VALUE ? 0 : 1;
}
