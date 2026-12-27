#include <string>
#include <vector>

#ifdef EXPECT_LIBCXX
static_assert(_LIBCPP_VERSION > 0);
#else
static_assert(__GLIBCXX__ > 0);
#endif

std::vector<std::string> names()
{
  return {"probe"};
}
int* ptr = 0;
