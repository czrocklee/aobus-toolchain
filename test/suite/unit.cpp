// SPDX-License-Identifier: MIT

#include "value.h"

#include <catch2/catch_test_macros.hpp>

TEST_CASE("negative input is invalid", "[negative]")
{
  CHECK(score(-3) == -1);
}

TEST_CASE("zero earns no points", "[zero]")
{
  CHECK(score(0) == 0);
}
