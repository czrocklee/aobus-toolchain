static_assert(__cplusplus == 202002L);

#if !defined(__cpp_exceptions) || defined(NDEBUG)
#error "The application must not inherit the LLVM plugin ABI"
#endif

int probeInput()
{
  return 0;
}

int main()
{
  return probeInput();
}
