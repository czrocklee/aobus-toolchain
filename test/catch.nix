pkgs: let
  catch = pkgs.catch2_3;
  lib = "${pkgs.lib.getLib catch}/lib";
in
  pkgs.writeText "catch2-sdk.json" (
    builtins.toJSON {
      catch2 = {
        testonly = true;
        includes = ["${pkgs.lib.getDev catch}/include"];
        static = [
          "${lib}/libCatch2Main.a"
          "${lib}/libCatch2.a"
        ];
      };
    }
  )
