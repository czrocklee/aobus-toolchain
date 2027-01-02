// SPDX-License-Identifier: MIT

#include <clang-tidy/ClangTidyCheck.h>
#include <clang-tidy/ClangTidyModule.h>
#include <clang/AST/Expr.h>
#include <clang/ASTMatchers/ASTMatchFinder.h>
#include <clang/ASTMatchers/ASTMatchers.h>
#include <clang/Basic/Diagnostic.h>
#include <clang/Basic/Version.h>
#include <llvm/Config/llvm-config.h>

#ifdef _MSC_VER
static_assert(__cplusplus == _MSVC_LANG && _MSVC_LANG > 202002L);
#else
static_assert(__cplusplus > 202302L);
#endif

#ifndef NDEBUG
#error "The release SDK requires NDEBUG"
#endif

namespace
{
  class ProbeCheck final : public clang::tidy::ClangTidyCheck
  {
  public:
    using ClangTidyCheck::ClangTidyCheck;

    void registerMatchers(clang::ast_matchers::MatchFinder* finder) override
    {
      using namespace clang::ast_matchers;
      finder->addMatcher(functionDecl(hasName("probeInput")).bind("input"), this);
    }

    void check(clang::ast_matchers::MatchFinder::MatchResult const& result) override
    {
      diag(result.Nodes.getNodeAs<clang::FunctionDecl>("input")->getLocation(),
           "consumer probe matched (LLVM " LLVM_VERSION_STRING ", Clang " CLANG_VERSION_STRING ", host %0)")
        << clang::getClangFullVersion();
    }
  };

  class UseMillisecondsCheck final : public clang::tidy::ClangTidyCheck
  {
  public:
    using ClangTidyCheck::ClangTidyCheck;

    void registerMatchers(clang::ast_matchers::MatchFinder* finder) override
    {
      using namespace clang::ast_matchers;
      auto const legacy = declRefExpr(to(functionDecl(hasName("::timing::toMillis")))).bind("callee");
      finder->addMatcher(callExpr(isExpansionInMainFile(), callee(expr(ignoringParenImpCasts(legacy)))), this);
    }

    void check(clang::ast_matchers::MatchFinder::MatchResult const& result) override
    {
      auto const* callee = result.Nodes.getNodeAs<clang::DeclRefExpr>("callee");
      auto const location = callee->getLocation();
      auto const diagnostic = diag(location, "use 'timing::toMilliseconds' instead of 'timing::toMillis'");
      if (location.isFileID())
      {
        // A using-declaration for the old name does not import the replacement.
        diagnostic << clang::FixItHint::CreateReplacement(
          location, callee->hasQualifier() ? "toMilliseconds" : "::timing::toMilliseconds");
      }
    }
  };

  class ProbeModule final : public clang::tidy::ClangTidyModule
  {
  public:
    void addCheckFactories(clang::tidy::ClangTidyCheckFactories& factories) override
    {
      factories.registerCheck<ProbeCheck>("consumer-probe");
      factories.registerCheck<UseMillisecondsCheck>("consumer-use-milliseconds");
    }
  };

  clang::tidy::ClangTidyModuleRegistry::Add<ProbeModule> const kRegistration{"consumer", "Consumer probe"};
} // namespace
