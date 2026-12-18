{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    let
      lockName = ".build.lock";

      # --- [TREES]

      trees = {
        dotnet = ''
          case ''${1-} in
            (build|clean|pack|publish|restore|run|test|watch) ;;
            (msbuild) [[ -z ''${(M)@[2,-1]:#(#i)[-/](-|)(getproperty|getitem|preprocess|pp)(|[:=]*)} || -n ''${(M)@[2,-1]:#(#i)[-/](-|)(t|target|gettargetresult|r|restore)(|[:=]*)} ]] ;;
            (*) false ;;
          esac && {
            start=( ''${^~''${(b)@[2,-1]}}(N:A) $PWD )
            start=''${start[1]}
            [[ -d $start ]] || start=''${start:h}
            trees=( $start/(../)#Directory.Build.props(N:A:h) $start )
            trees=( ''${trees[1]} )
          }
        '';
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
        xcodebuild = ''
          zparseopts -E -a queries list showBuildSettings showdestinations showTestPlans \
            derivedDataPath:=derived clonedSourcePackagesDirPath:=cloned xctestrun:=testrun
          (( $#queries )) || trees=( ''${derived[-1]:+''${derived[-1]:a}} ''${cloned[-1]:+''${cloned[-1]:a}} ''${testrun[-1]:+''${testrun[-1]:a:h:h:h}} )
        '';
      };

      # --- [LOCKS]

      locks = pkgs.writeScript "build-locks" ''
        #!${lib.getExe pkgs.zsh} -f
        zmodload zsh/system zsh/files
        setopt err_exit extended_glob
        tool=''${0:t}
        path=( ''${path[''${path[(I)''${0:h}]}+1,-1]} )
        trees=()
        case $tool in
        ${lib.concatMapAttrsStringSep "\n" (tool: body: "(${tool})\n${body};;") trees}
        esac
        for tree in ''${(ou)trees}; do
          mkdir -p $tree
          : >>$tree/${lockName}
          zsystem flock -t 0 -e $tree/${lockName} 2>/dev/null || {
            print -u2 -r -- "$tool: waiting for $tree, which another build holds"
            zsystem flock -e $tree/${lockName}
          }
        done
        exec $tool "$@"
      '';
      tools = pkgs.linkFarm "build-locks" (
        lib.mapAttrsToList (tool: _: {
          name = "bin/${tool}";
          path = locks;
        }) trees
      );
    in
    {

      # --- [PACKAGES]

      local.shell.prependPath = [ "${tools}/bin" ];

      # --- [GIT]

      programs.git.ignores = [ lockName ];
    };
}
