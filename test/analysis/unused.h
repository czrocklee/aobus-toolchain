// SPDX-License-Identifier: MIT

#pragma once

static_assert(__cplusplus > 202302L);
static_assert(LOCAL_VALUE == 7);
constexpr int kUnused = 1;
int probeInput();
