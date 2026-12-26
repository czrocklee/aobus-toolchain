#include "value.h"
#include <cstdio>

int main() {
  int input;
  if (std::scanf("%d", &input) != 1)
    return 2;
  std::printf("%d\n", score(input));
}
