// SPDX-License-Identifier: MIT

#include "value.h"

int score(int input)
{
  if (input < 0)
  {
    return -1;
  }
  if (input == 0)
  {
    return 0;
  }
  if (input > 50)
  {
    return 100;
  }
  return input * 2;
}
