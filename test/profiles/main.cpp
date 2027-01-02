// SPDX-License-Identifier: MIT

#include <cstdio>

static_assert(__cplusplus > 202302L);

int answer(int index);

int main(int argc, char** /*argv*/)
{
#ifdef __OPTIMIZE__
  std::fputs("optimized ", stdout);
#else
  std::fputs("unoptimized ", stdout);
#endif
#ifdef NDEBUG
  std::puts("release");
#else
  std::puts("assertions");
#endif
  return answer(static_cast<int>(argc == 1)) == 42 ? 0 : 1;
}
