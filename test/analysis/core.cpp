#include "core.h"

#include <api/detail.h>
#include <number.h>

#include <cstdlib>
#include <vector>

static_assert(__cplusplus > 202302L);
static_assert(LOCAL_VALUE == expected);

int probeInput()
{
  return std::vector<int>{LOCAL_VALUE}.front();
}

int answer()
{
  int* p = 0;
  return p ? 0 : probeInput() + adjustment + offset + number + SDK_BONUS;
}
