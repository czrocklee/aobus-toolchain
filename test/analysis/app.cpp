// SPDX-License-Identifier: MIT

#include "core.h"

#include <cstdio>

static_assert(__cplusplus == 202002L);

#ifdef LOCAL_VALUE
#error "Private defines must not reach callers"
#endif

int probeInput();

int main()
{
  std::printf("%d\n", answer());
}
