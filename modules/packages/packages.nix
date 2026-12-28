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
            blender-daily
            rhino-daily
            rhino-sdk-cpp
            rhino-sdk-dotnet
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
              darwin = "${
                pkgs.runCommand "blender-${blender-daily.version}" { nativeBuildInputs = [ pkgs._7zz ]; } ''
                  7zz x -bso0 -snl -o"$out" ${
                    pkgs.fetchurl blender-daily.assets.${hostPlatform.system}
                  } Blender/Blender.app
                ''
              }/Blender/Blender.app/Contents/MacOS/Blender";
              linux = lib.getExe pkgs.local.blender-daily;
            }
            .${hostPlatform.parsed.kernel.name};
          references = available {
            blender = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
              pname = "blender-python-api";
              inherit (blender-daily) version;
              src = pkgs.fetchFromGitea blender-daily.checkout;
              env.BLENDER_DOC_OFFLINE = 1;
              preBuild = ''export HOME="$TMPDIR"'';
              buildFlags = [ "python_stubs" ];
              makeFlags = [
                "BLENDER_BIN=${blender}"
                "PYTHON=${lib.getExe (pkgs.python3.withPackages (p: [ p.docutils ]))}"
              ];
              installPhase = ''
                mkdir "$out"
                cp -R doc/python_api/{stubs,sphinx-in,examples} scripts/templates_py release/license/spdx/GPL-2.0-or-later.txt "$out/"
                grep -rlZ ':: __/' "$out/sphinx-in" --include='*.rst' | xargs -0 -r sed -i \
                  -e 's|:: __/examples/|:: ../examples/|g' -e 's|:: __/__/__/scripts/templates_py/|:: ../templates_py/|g'
                rm -r "$out/sphinx-in/__"/{examples,__/__/scripts/templates_py}
                find "$out/sphinx-in/__" -depth -type d -empty -delete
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
              meta.platforms = lib.attrNames blender-daily.assets;
            });
            rhino =
              let
                cpp = rhino-sdk-cpp.assets.${hostPlatform.system};
                revision = "5278f4bcb0b9655c39737173bbf486ccf18c7ea6";
                license = pkgs.fetchurl {
                  url = "https://raw.githubusercontent.com/mcneel/developer.rhino3d.com/${revision}/content/en/license/index.md";
                  hash = "sha256-TfuJm1ZvuwOYI1YEuQStIx9rNlHpdRchh74HXY8Q6QA=";
                };
                year = "20${builtins.substring 0 2 (lib.versions.patch rhino-daily.version)}";
                major = lib.versions.major rhino-daily.version;
                resources = lib.escapeShellArg "*/Rhino ${major}.app/Contents/Frameworks/RhCore.framework/Versions/A/Resources";
              in
              pkgs.runCommand "rhino-api-reference-${rhino-daily.version}"
                {
                  nativeBuildInputs = [ pkgs._7zz ];
                  meta.platforms = lib.platforms.darwin;
                }
                ''
                  mkdir -p "$out/managed"
                  7zz e -bso0 ${
                    pkgs.fetchurl { inherit (rhino-daily) url hash; }
                  } ${resources}/{RhinoCommon.{dll,xml},Rhino.UI.dll,Eto.dll,ManagedPlugIns/{GrasshopperPlugin.rhp/{Grasshopper,GH_IO},Grasshopper2Plugin.rhp/{Grasshopper2,GrasshopperIO}}.{dll,xml}}
                  mv {RhinoCommon,Grasshopper,GH_IO,Grasshopper2,GrasshopperIO}.{dll,xml} Rhino.UI.dll Eto.dll "$out/managed/"
                  install -m644 ${pkgs.local.rhino-sdk-dotnet}/rhinocommon/*/{lib/net8.0/Eto.xml,Eto-LICENSE.txt} "$out/managed/"
                  ln -s ${pkgs.local.rhino-sdk-cpp} "$out/cpp"
                  sed -n -e 's/^title = "\(.*\)"$/\1/p' -e '1,/^+++$/d' -e 's/{{< year >}}/${year}/g' -e p ${license} > "$out/LICENSE.txt"
                  ${provenance [
                    {
                      file = "LICENSE.txt";
                      inherit (license) url;
                      inherit revision;
                      title = "Rhino SDK and API license";
                    }
                    {
                      file = "cpp";
                      inherit (cpp) url;
                      revision = rhino-sdk-cpp.version;
                      title = "Rhino C++ SDK";
                    }
                    {
                      file = "cpp/{XCConfig,samples,script,README.md}";
                      inherit (rhino-xcode) url;
                      revision = rhino-xcode.version;
                      title = "Mac SDK settings, samples and tools";
                    }
                    {
                      file = "cpp/lib/*.tbd";
                      inherit (rhino-daily) url;
                      revision = rhino-daily.version;
                      title = "Mac link stubs";
                    }
                    {
                      file = "managed";
                      inherit (rhino-daily) url;
                      revision = rhino-daily.version;
                      title = "RhinoCommon, Grasshopper and Grasshopper 2";
                    }
                    {
                      file = "managed/Eto.xml";
                      inherit (rhino-sdk-dotnet.assets.${hostPlatform.system}) url;
                      revision = rhino-sdk-dotnet.version;
                      title = "Eto API documentation";
                    }
                    {
                      file = "managed/Eto-LICENSE.txt";
                      inherit (manifest.pins.rhinocommon) url;
                      revision = manifest.pins.rhinocommon.version;
                      title = "Eto license";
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
                exec rsync -rcLp --chmod=u+w --mkpath --delete -- ${reference}/ "''${1:?supply the reference directory}/"
              '';
            }
          )
        ) references;

      # --- [OUTPUTS]

      config.apps = lib.mapAttrs (_: drv: {
        program = drv;
        meta = { inherit (drv.meta) description; };
      }) config.local.apps;

      config.packages = localPackages // available (lib.intersectAttrs manifest.tools.dotnet pkgs.local);
    };
}
