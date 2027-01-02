// SPDX-License-Identifier: MIT

// Keep the global externally mutable so TSan instruments a real read instead of a folded constant.
// NOLINTNEXTLINE(cppcoreguidelines-avoid-non-const-global-variables,misc-use-internal-linkage)
int value = INPUT_VALUE;

// profiles.sh checks that only LTO inlines this call across the archive boundary.
// NOLINTNEXTLINE(misc-use-internal-linkage)
int answer(int index)
{
  return value * index;
}
