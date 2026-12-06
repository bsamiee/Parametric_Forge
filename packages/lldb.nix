{
  pkgs,
}:
pkgs.llvmPackages_23.lldb.overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
  '';
  doInstallCheck = false;
})
