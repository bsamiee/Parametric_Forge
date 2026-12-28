{
  lib,
  pkgs,
}:
let

  # --- [LIBRARIES] ----------------------------------------------------------------------

  stated =
    field:
    lib.concatMap (component: lib.toList (component.${field} or [ ])) (
      lib.attrValues pkgs.playwright-driver.components
    );
  glvnd = pkgs.libglvnd.override {
    addDriverRunpath = pkgs.addDriverRunpath // {
      driverLink = pkgs.mesa;
    };
  };
  closure = pkgs.closureInfo {
    rootPaths =
      map (package: package.lib or package.out or package) (
        stated "buildInputs"
        ++ stated "runtimeDependencies"
        ++ [
          pkgs.ffmpeg-headless
          pkgs.gtk4
          pkgs.libsecret
        ]
      )
      ++ map dirOf (lib.concatMap (lib.splitString ":") (stated "appendRunpaths"));
  };

  # --- [LOADER] -------------------------------------------------------------------------

  folder = "$XDG_CACHE_HOME/playwright-nix-ld";
  program = pkgs.writeShellApplication {
    name = "playwright-nix-ld";
    runtimeInputs = [
      pkgs.gawk
      pkgs.patchelfUnstable
      pkgs.pax-utils
      pkgs.util-linux
    ];
    text = ''
      loader="${folder}/nix-ld"
      exec {lock}<"${folder}"
      flock "$lock"
      nix build --out-link "$loader" ${pkgs.nix-ld}
      scanelf --recursive --symlink --nobanner --format '%i|%F' "${folder}/" |
        awk --field-separator='|' --assign own="$loader/libexec/nix-ld" '$1 != "" && $1 != own { print substr($0, length($1) + 2) }' |
        xargs --no-run-if-empty --delimiter='\n' patchelf --no-clobber-old-sections --set-interpreter "$loader/libexec/nix-ld"
    '';
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.runCommand "playwright-nix-ld"
  {
    passthru = {
      store = folder;
      variables = {
        GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";
        GST_PLUGIN_SYSTEM_PATH_1_0 = lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" [
          pkgs.gst_all_1.gstreamer
          pkgs.gst_all_1.gst-plugins-base
          pkgs.gst_all_1.gst-plugins-good
          pkgs.gst_all_1.gst-plugins-bad
          pkgs.gst_all_1.gst-libav
        ];
        PLAYWRIGHT_BROWSERS_PATH = folder;
        PLAYWRIGHT_HOST_PLATFORM_OVERRIDE = "ubuntu24.04-${pkgs.stdenv.hostPlatform.node.arch}";
        PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
      };
    };
    meta = {
      description = "Sets nix-ld as loader of the browsers Playwright downloads, with the libraries they load";
      mainProgram = program.name;
      platforms = lib.platforms.linux;
    };
  }
  ''
    mkdir -p "$out/bin" "$out/lib"
    ln -s ${lib.getExe program} "$out/bin"
    find ${glvnd} $(<${closure}/store-paths) -mindepth 2 -maxdepth 2 -path '*/lib/*.so*' -print0 |
      xargs -0 cp --symbolic-link --update=none --target-directory="$out/lib"
  ''
