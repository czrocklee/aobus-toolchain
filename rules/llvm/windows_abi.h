// SPDX-License-Identifier: MIT

#ifdef _WIN32
#if !defined(_M_X64) || !defined(_MSC_VER) || defined(__clang__)
#error "The Windows clang-tidy host requires MSVC x64"
#endif

#if !defined(NDEBUG) || defined(_DEBUG) || !defined(_MT) || defined(_DLL)
#error "The Windows clang-tidy host requires the release static CRT"
#endif

#include <yvals.h>
#if !defined(_HAS_EXCEPTIONS) || !defined(_ITERATOR_DEBUG_LEVEL)
#error "The Windows clang-tidy host requires MSVC STL ABI settings"
#elif defined(_CPPRTTI) || defined(_CPPUNWIND) || _HAS_EXCEPTIONS || _ITERATOR_DEBUG_LEVEL != 0
#error "Windows clang-tidy host: incompatible MSVC ABI (RTTI, exceptions or iterator debugging)"
#endif
#endif
