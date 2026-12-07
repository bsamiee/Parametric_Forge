{
  pkgs,
  stdenv,
}:
if stdenv.hostPlatform.isDarwin then
  pkgs.llvmPackages_23.lldb.overrideAttrs (
    _finalAttrs: old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
      doInstallCheck = false;
      passthru = (old.passthru or { }) // {
        ciWeight = 40;
      };
    }
  )
else
  pkgs.llvmPackages_23.lldb
