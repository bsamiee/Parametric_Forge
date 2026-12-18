{ config, lib, ... }:
let
  inherit (config.local) manifest;
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    packageFor =
      pkgs: name:
      lib.findFirst (lib.meta.availableOn pkgs.stdenv.hostPlatform) pkgs.${name} (
        lib.optional (pkgs.local or { } ? ${name}) pkgs.local.${name}
      );
  };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { config, pkgs, ... }:
    let
      available = lib.filterAttrs (_: lib.meta.availableOn pkgs.stdenv.hostPlatform);
      localPackages = available (lib.intersectAttrs manifest.recipes pkgs.local);
      transitiveDeps =
        builtins.genericClosure {
          startSet = lib.mapAttrsToList (key: _: { inherit key; }) localPackages;
          operator =
            { key }:
            lib.attrNames (pkgs.local.${key}.override.__functionArgs or { })
            |> lib.filter (dep: dep != key && lib.isDerivation (pkgs.local.${dep} or null))
            |> map (dep: {
              key = dep;
            });
        }
        |> lib.catAttrs "key";
      extraNames =
        transitiveDeps ++ lib.attrNames manifest.tools.dotnet
        |> lib.filter (name: !(localPackages ? ${name}));
    in
    {

      # --- [OPTIONS]

      options.local.apps = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
      };

      # --- [MODULE_ARGUMENTS]

      config._module.args = { inherit localPackages; };

      # --- [SDK_REFERENCES]

      config.local.apps =
        let
          inherit (manifest.pins)
            blender-daily-linux
            blender-mac
            rhino-mac
            rhino-sdk-cpp
            rhino-xcode
            ;
          inherit (pkgs.stdenv) hostPlatform;
          provenance = rows: ''
            printf '%s\t%s\t%s\t%s\t%s\n' file url revision retrieved title ${
              lib.concatMapStringsSep " " (
                row:
                "${
                  lib.escapeShellArgs [
                    row.file
                    row.url
                    row.revision
                  ]
                } \"$(date -u +%F)\" ${lib.escapeShellArg row.title}"
              ) rows
            } > "$out/sources.tsv"
          '';
          blender =
            {
              darwin = {
                pin = blender-mac;
                program = "${
                  pkgs.runCommand "blender-${blender-mac.version}" { nativeBuildInputs = [ pkgs._7zz ]; } ''
                    7zz x -bso0 -snl -o"$out" ${pkgs.fetchurl { inherit (blender-mac) url hash; }} Blender/Blender.app
                  ''
                }/Blender/Blender.app/Contents/MacOS/Blender";
              };
              linux = {
                pin = blender-daily-linux;
                program = lib.getExe pkgs.local.blender-daily-linux;
              };
            }
            .${hostPlatform.parsed.kernel.name};
          references = available {
            blender = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
              pname = "blender-python-api";
              inherit (blender.pin) version;
              src = pkgs.fetchFromGitea blender.pin.checkout;
              env.BLENDER_DOC_OFFLINE = 1;
              preBuild = ''export HOME="$TMPDIR"'';
              buildFlags = [ "python_stubs" ];
              makeFlags = [
                "BLENDER_BIN=${blender.program}"
                "PYTHON=${lib.getExe (pkgs.python3.withPackages (p: [ p.docutils ]))}"
              ];
              installPhase = ''
                mkdir "$out"
                cp -R doc/python_api/{stubs,sphinx-in,examples} release/license/spdx/GPL-2.0-or-later.txt "$out/"
                ${provenance [
                  {
                    file = ".";
                    url = finalAttrs.src.gitRepoUrl;
                    revision = finalAttrs.src.rev;
                    title = "Blender Python API";
                  }
                ]}
              '';
              dontFixup = true;
              meta.platforms = lib.platforms.darwin ++ pkgs.local.blender-daily-linux.meta.platforms;
            });
            rhino =
              let
                cpp = rhino-sdk-cpp.assets.${hostPlatform.system};
                revision = "5278f4bcb0b9655c39737173bbf486ccf18c7ea6";
                license = pkgs.fetchurl {
                  url = "https://raw.githubusercontent.com/mcneel/developer.rhino3d.com/${revision}/content/en/license/index.md";
                  hash = "sha256-TfuJm1ZvuwOYI1YEuQStIx9rNlHpdRchh74HXY8Q6QA=";
                };
                year = "20${builtins.substring 0 2 (lib.versions.patch rhino-mac.version)}";
                major = lib.versions.major rhino-mac.version;
                resources = lib.escapeShellArg "*/Rhino ${major}.app/Contents/Frameworks/RhCore.framework/Versions/A/Resources";
              in
              pkgs.runCommand "rhino-api-reference-${rhino-mac.version}"
                {
                  nativeBuildInputs = [ pkgs._7zz ];
                  meta.platforms = lib.platforms.darwin;
                }
                ''
                  mkdir -p "$out"/{gh2,rhino/managed}
                  7zz e -bso0 ${
                    pkgs.fetchurl { inherit (rhino-mac) url hash; }
                  } ${resources}/{RhinoCommon.{dll,xml},Rhino.UI.dll,Eto.dll,ManagedPlugIns/Grasshopper2Plugin.rhp/{Grasshopper2,GrasshopperIO}.{dll,xml}}
                  mv RhinoCommon.{dll,xml} Rhino.UI.dll Eto.dll "$out/rhino/managed/"
                  mv {Grasshopper2,GrasshopperIO}.{dll,xml} "$out/gh2/"
                  ln -s ${pkgs.local.rhino-sdk-cpp} "$out/rhino/cpp"
                  sed -n -e 's/^title = "\(.*\)"$/\1/p' -e '1,/^+++$/d' -e 's/{{< year >}}/${year}/g' -e p ${license} > "$out/LICENSE.txt"
                  ${provenance [
                    {
                      file = "LICENSE.txt";
                      inherit (license) url;
                      inherit revision;
                      title = "Rhino SDK and API license";
                    }
                    {
                      file = "rhino/cpp";
                      inherit (cpp) url;
                      revision = rhino-sdk-cpp.version;
                      title = "Rhino C++ SDK";
                    }
                    {
                      file = "rhino/cpp/XCConfig";
                      inherit (rhino-xcode) url;
                      revision = rhino-xcode.version;
                      title = "Xcode settings";
                    }
                    {
                      file = "rhino/cpp/lib/*.tbd";
                      inherit (rhino-mac) url;
                      revision = rhino-mac.version;
                      title = "Mac link stubs";
                    }
                    {
                      file = "rhino/managed,gh2";
                      inherit (rhino-mac) url;
                      revision = rhino-mac.version;
                      title = "RhinoCommon and Grasshopper 2";
                    }
                  ]}
                '';
          };
        in
        lib.mapAttrs' (
          sdk: reference:
          let
            name = "${sdk}-sdk-reference";
          in
          lib.nameValuePair name (
            pkgs.writeShellApplication {
              inherit name;
              meta.description = "Replace the supplied directory with the ${sdk} SDK reference";
              runtimeInputs = [ pkgs.rsync ];
              text = ''
                exec rsync -rcL --chmod=u+w --mkpath --delete -- ${reference}/ "''${1:?supply the reference directory}/"
              '';
            }
          )
        ) references;

      # --- [OUTPUTS]

      config.apps = lib.mapAttrs (_: drv: {
        program = drv;
        meta = { inherit (drv.meta) description; };
      }) config.local.apps;

      config.packages = localPackages // available (lib.getAttrs extraNames pkgs.local);
    };
}
