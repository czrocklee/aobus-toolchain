static_assert(__cplusplus == 202002L);

#if !defined(__cpp_exceptions) || (defined(EXPECT_ASSERTIONS) && defined(NDEBUG))
#error "The application must not inherit the LLVM plugin ABI"
#endif

namespace
{
  int probeInput()
  {
    return 0;
  }
} // namespace

int main()
{
  return probeInput();
}
