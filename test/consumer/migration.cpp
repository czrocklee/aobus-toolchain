// SPDX-License-Identifier: MIT

namespace
{
  namespace timing
  {
    constexpr int toMilliseconds(int seconds)
    {
      return seconds * 1000;
    }

    [[maybe_unused]] constexpr int toMillis(int seconds)
    {
      return toMilliseconds(seconds);
    }
  } // namespace timing

  namespace video
  {
    constexpr int toMillis(int frames)
    {
      return frames * 1000 / 60;
    }
  } // namespace video
} // namespace

int main()
{
  namespace wall = timing;
  using timing::toMillis;
  auto const frameTime = video::toMillis(60);
  return wall::toMillis(1) == frameTime && toMillis(2) == 2 * frameTime ? 0 : 1;
}
