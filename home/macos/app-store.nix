{
  lib,
  pkgs,
  ...
}:
let
  apps = {
    Developer = 640199958;
    Drafts = 1435957248;
    Xcode = 497799835;
    "Microsoft Word" = 462054704;
    "Microsoft Excel" = 462058435;
  };
  rootSetup.Xcode =
    app:
    let
      developer = lib.escapeShellArg "${app}/Contents/Developer";
    in
    "[[ \${ /usr/bin/xcode-select --print-path 2>/dev/null; } == ${developer} ]] || run --quiet /usr/bin/sudo -n /usr/bin/xcode-select --switch ${developer}";
  minutes = 60;
in
{
  home.packages = [ pkgs.mas ];

  # --- [MAC_APP_STORE]
  home.activation.appStoreApps = lib.hm.dag.entryAfter [ "writeBoundary" ] (
    apps
    |> lib.mapAttrsToList (
      name: id:
      let
        app = "/Applications/${name}.app";
        install = "[[ -d ${lib.escapeShellArg app} ]] || run ${lib.getExe' pkgs.coreutils "timeout"} ${toString (minutes * 60)} ${lib.getExe pkgs.mas} install ${toString id}";
        report = ''echo "app-store: ${name} is not installed (mas failed or passed ${toString minutes} minutes), the next switch retries" >&2'';
      in
      if rootSetup ? ${name} then
        ''
          if ${install}; then
            ${rootSetup.${name} app}
          else
            ${report}
          fi
        ''
      else
        ''
          ${install} || ${report}
        ''
    )
    |> lib.concatStrings
  );
}
