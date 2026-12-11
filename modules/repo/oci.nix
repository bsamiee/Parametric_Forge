{ config, lib, ... }:
let
  flakeConfig = config;

  # --- [BUILDERS] -----------------------------------------------------------------------

  mkMultiArchIndex =
    pkgs:
    {
      name,
      tag ? "latest",
      perArch,
      annotations ? { },
    }:
    let
      arches = lib.attrNames perArch;
      archSrcs = lib.mapAttrs (_: src: "${src}") perArch;
      annotationArgs = lib.concatLists (
        lib.mapAttrsToList (k: v: [
          "--annotation"
          "${k}=${v}"
        ]) annotations
      );
    in
    pkgs.stdenvNoCC.mkDerivation {
      pname = "${
        lib.replaceStrings
          [
            "/"
            ":"
          ]
          [
            "-"
            "-"
          ]
          name
      }-index";
      version = tag;
      __structuredAttrs = true;
      strictDeps = true;
      dontUnpack = true;
      nativeBuildInputs = [ pkgs.regclient.regctl ];
      inherit
        annotationArgs
        arches
        archSrcs
        name
        tag
        ;
      buildPhase = ''
        runHook preBuild
        layout="$TMPDIR/oci-layout"
        mkdir -p "$layout"
        refs=()
        for arch in "''${arches[@]}"; do
          src="''${archSrcs[$arch]}"
          if [[ -x $src && ! -d $src ]]; then
            "$src" >"$TMPDIR/$arch.tar"
            regctl image import "ocidir://$layout:$arch" "$TMPDIR/$arch.tar"
            rm -f "$TMPDIR/$arch.tar"
          else
            regctl image import "ocidir://$layout:$arch" "$src"
          fi
          refs+=(--ref "ocidir://$layout:$arch")
        done
        regctl index create "ocidir://$layout:$tag" "''${annotationArgs[@]}" "''${refs[@]}"
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        regctl image export --name "$name:$tag" "ocidir://$layout:$tag" "$out"
        runHook postInstall
      '';
      passthru = {
        inherit perArch;
        inherit (pkgs.regclient) regctl;
      };
    };

  mkCrossMultiArchImage =
    pkgs:
    {
      name,
      tag ? "latest",
      crossSystems ? {
        amd64 = "x86_64-linux";
        arm64 = "aarch64-linux";
      },
      annotations ? { },
      mkImage,
    }:
    let
      buildSys = pkgs.stdenv.buildPlatform.system;
      perArch = lib.mapAttrs (
        _: crossSystem:
        let
          crossPkgs =
            if crossSystem == buildSys then
              pkgs
            else
              import pkgs.path {
                localSystem = buildSys;
                inherit crossSystem;
                inherit (pkgs) config overlays;
              };
        in
        crossPkgs.dockerTools.streamLayeredImage (mkImage crossPkgs)
      ) crossSystems;
    in
    mkMultiArchIndex pkgs {
      inherit
        name
        tag
        perArch
        annotations
        ;
    };

  mkNixDevImage =
    pkgs:
    {
      name ? "nix-dev",
      tag ? "latest",
      user ? "dev",
      uid ? 1000,
      gid ? 100,
      group ? "users",
      extraContents ? [ ],
      extraNixConf ? "",
      experimentalFeatures ? (
        flakeConfig.flake.lib.ciNixConf.base."experimental-features" or [
          "nix-command"
          "flakes"
          "pipe-operators"
          "blake3-hashes"
          "fetch-closure"
        ]
      ),
      env ? [ ],
      cmd ? [ "/bin/sh" ],
      config ? { },
    }:
    let
      homeDir = "/home/${user}";
      nixConf = pkgs.writeTextDir "etc/nix/nix.conf" ''
        sandbox = false
        experimental-features = ${lib.concatStringsSep " " experimentalFeatures}
        build-users-group =
        ${extraNixConf}
      '';
      nss = pkgs.dockerTools.fakeNss.override {
        extraPasswdLines = [
          "${user}:x:${toString uid}:${toString gid}:${user}:${homeDir}:/bin/sh"
        ];
        extraGroupLines = [
          "${group}:x:${toString gid}:"
        ];
      };
      defaultEnv = [
        "HOME=${homeDir}"
        "USER=${user}"
        "PATH=/bin:/usr/bin"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
        "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      ]
      ++ env;
    in
    pkgs.dockerTools.streamLayeredImage {
      inherit
        name
        tag
        uid
        gid
        ;
      uname = user;
      gname = group;
      includeNixDB = true;
      contents = [
        pkgs.dockerTools.binSh
        pkgs.dockerTools.usrBinEnv
        pkgs.dockerTools.caCertificates
        nss
        pkgs.nixVersions.latest
        pkgs.gitMinimal
        pkgs.busybox
        nixConf
      ]
      ++ extraContents;
      fakeRootCommands = ''
        mkdir -p ./tmp ./var/tmp ./nix/var/nix/profiles/per-user/${user} ./home/${user}
        chmod 1777 ./tmp ./var/tmp
        chown -R ${toString uid}:${toString gid} ./home/${user} ./nix
      '';
      config = {
        User = "${toString uid}:${toString gid}";
        WorkingDir = homeDir;
        Cmd = cmd;
      }
      // config
      // {
        Env = defaultEnv ++ (config.Env or [ ]);
      };
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib.oci = {
    inherit
      mkMultiArchIndex
      mkCrossMultiArchImage
      mkNixDevImage
      ;
  };
}
