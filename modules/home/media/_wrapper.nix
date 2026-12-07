# --- [WRAPPER] --------------------------------------------------------------------------

pkgs:
{
  package,
  bin ? package.meta.mainProgram,
  args,
}:
pkgs.symlinkJoin {
  inherit (package) pname version;
  paths = [ package ];
  meta.mainProgram = bin;
  nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
  postBuild = ''wrapProgram "$out/bin/${bin}" ${pkgs.lib.escapeShellArgs args}'';
}
