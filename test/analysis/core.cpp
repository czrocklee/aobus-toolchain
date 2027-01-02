// SPDX-License-Identifier: MIT

#include "core.h"

#include <api/detail.h>
#include <number.h>

#include <vector>

static_assert(__cplusplus > 202302L);
static_assert(LOCAL_VALUE == kExpected);

namespace
{
  int probeInput()
  {
    return std::vector<int>{LOCAL_VALUE}.front();
  }
} // namespace

int answer()
{
  return probeInput() + kAdjustment + kOffset + number + SDK_BONUS;
}
