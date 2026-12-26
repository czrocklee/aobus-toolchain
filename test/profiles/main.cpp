#include <cstdio>

static_assert(__cplusplus > 202302L);

int answer(int index);

int main(int argc, char **) {
#ifdef __OPTIMIZE__
  std::printf("optimized ");
#else
  std::printf("unoptimized ");
#endif
#ifdef NDEBUG
  std::puts("release");
#else
  std::puts("assertions");
#endif
  return answer(argc == 1) == 42 ? 0 : 1;
}
