// SPDX-License-Identifier: MIT

#include <string>
#include <type_traits>
#include <vector>

#ifdef EXPECT_LIBCXX
static_assert(_LIBCPP_VERSION > 0);
#elif !defined(__GLIBCXX__) || __GLIBCXX__ <= 0
#error "Expected libstdc++"
#endif

static_assert(std::is_constructible_v<std::string, char const*>);
static_assert(std::is_default_constructible_v<std::vector<std::string>>);
