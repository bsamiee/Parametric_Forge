{ config, lib, ... }:
let
  inherit (config.local) applications manifest;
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

      config.local.apps = lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
        sdk-reference =
          let
            inherit (manifest.pins) rhino-mac rhino-sdk-cpp rhino-xcode;
            blender = lib.escapeShellArg "${applications.blender.path}/Contents/MacOS/Blender";
            cpp = rhino-sdk-cpp.assets.${pkgs.stdenv.hostPlatform.system};
            python = pkgs.python3.withPackages (p: [ p.docutils ]);
            rhino = pkgs.fetchurl { inherit (rhino-mac) url hash; };
            major = lib.versions.major rhino-mac.version;
            resources = lib.escapeShellArg "*/Rhino ${major}.app/Contents/Frameworks/RhCore.framework/Versions/A/Resources";
          in
          pkgs.writeShellApplication {
            name = "sdk-reference";
            meta.description = "Refresh Rhino and Blender SDK references in the supplied directory";
            runtimeInputs = [
              pkgs._7zz
              pkgs.gnumake
              pkgs.rsync
              pkgs.curl
              pkgs.coreutils
            ];
            text = ''
              destination="$(realpath -m "''${1:?supply the SDK directory}")"
              work="$(mktemp -d)"
              trap 'rm -rf "$work"' EXIT
              cd "$work"
              revision="$(${blender} --version | awk '/build hash:/ {print $3}')"
              source="https://codeload.github.com/blender/blender/tar.gz/''${revision:?}"
              curl -fsSL "$source" | tar -xz --strip-components=1 "blender-$revision/"{GNUmakefile,doc/python_api,scripts/templates_py,source/blender/bmesh/intern/bmesh_opdefines.cc,release/license/spdx/GPL-2.0-or-later.txt}
              BLENDER_DOC_OFFLINE=1 make python_stubs BLENDER_BIN=${blender} PYTHON=${lib.getExe python}
              mkdir -p blender rhino/{gh2,rhino/managed}
              mv doc/python_api/{stubs,sphinx-in,examples} release/license/spdx/GPL-2.0-or-later.txt blender/
              7zz e -bso0 ${rhino} ${resources}/{RhinoCommon.{dll,xml},Rhino.UI.dll,Eto.dll,ManagedPlugIns/Grasshopper2Plugin.rhp/{Grasshopper2,GrasshopperIO}.{dll,xml}}
              mv RhinoCommon.{dll,xml} Rhino.UI.dll Eto.dll rhino/rhino/managed/
              mv {Grasshopper2,GrasshopperIO}.{dll,xml} rhino/gh2/
              ln -s ${pkgs.local.rhino-sdk-cpp} rhino/rhino/cpp
              date="$(date -u +%F)"
              printf '%s\t%s\t%s\t%s\t%s\n' file url revision retrieved title \
                . "$source" "$revision" "$date" "Blender Python API" > blender/sources.tsv
              printf '%s\t%s\t%s\t%s\t%s\n' file url revision retrieved title \
                rhino/cpp ${cpp.url} ${rhino-sdk-cpp.version} "$date" "Rhino C++ SDK" \
                rhino/cpp/XCConfig ${rhino-xcode.url} ${rhino-xcode.version} "$date" "Xcode settings" \
                'rhino/cpp/lib/*.tbd' ${rhino-mac.url} ${rhino-mac.version} "$date" "Mac link stubs" \
                rhino/managed,gh2 ${rhino-mac.url} ${rhino-mac.version} "$date" "RhinoCommon and Grasshopper 2" > rhino/sources.tsv
              rsync -rcL --chmod=u+w --mkpath --delete --filter='P /rhino/LICENSE.txt' blender rhino "$destination/"
            '';
          };
      };

      # --- [OUTPUTS]

      config.apps = lib.mapAttrs (_: drv: {
        program = drv;
        meta = { inherit (drv.meta) description; };
      }) config.local.apps;

      config.packages = localPackages // available (lib.getAttrs extraNames pkgs.local);
    };
}
