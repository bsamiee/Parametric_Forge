{ nixVersions }:

# --- [PACKAGE] --------------------------------------------------------------------------

# Nix master whose fetcher fingerprints a dirty checkout holding unfetched submodules, so its source copy and evaluation are cached
(nixVersions.nixComponents_git.overrideScope (
  _: prev: {
    nix-fetchers = prev.nix-fetchers.overrideAttrs (old: {
      patches = old.patches or [ ] ++ [ ./git-submodule-fingerprint.patch ];
      # Component sources unpack at src/libfetchers, while the patch names paths from the repository root
      patchFlags = [ "-p3" ];
      doCheck = false;
      doInstallCheck = false;
    });
    # Skip compiling and running Nix's unit and functional test suites across all platforms on flake bumps
    nix-everything = prev.nix-everything.overrideAttrs {
      doCheck = false;
      doInstallCheck = false;
      checkInputs = [ ];
    };
  }
)).nix-everything
