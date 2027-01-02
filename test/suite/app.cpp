// SPDX-License-Identifier: MIT

#include "value.h"

#include <iostream>

int main()
{
  int input{};
  if (!(std::cin >> input))
  {
    return 2;
  }
  std::cout << score(input) << '\n';
}
