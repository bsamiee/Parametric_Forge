{
  config,
  lib,
  self,
  withSystem,
  ...
}:
let
  # Upstream vz-vm.nix asserts this host platform
  vzSystem = "aarch64-darwin";
  vzHosts = lib.filterAttrs (_: host: lib.elem "vm-vz" host.modalities) config.local.hosts;

  # --- [VM_RUNNER] ----------------------------------------------------------------------

  # The runner writes its disks into $VZVM_STATE_DIR, else into the caller's working directory
  mkVmRunner =
    pkgs: host:
    let
      runner = self.nixosConfigurations.${host.name}.config.system.build.vm;
    in
    pkgs.runCommandLocal "vm-${host.name}"
      {
        nativeBuildInputs = [ pkgs.makeShellWrapper ];
        meta = {
          inherit (runner.meta) mainProgram;
          description = "Run the ${host.name} NixOS VM under Apple Virtualization.framework";
          hydraPlatforms = [ ];
        };
      }
      ''
        makeShellWrapper ${lib.getExe runner} "$out/bin/${runner.meta.mainProgram}" \
          --run 'export VZVM_STATE_DIR="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${host.name}}"'
      '';
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit vzSystem; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, system, ... }:
    lib.mkIf (system == vzSystem) {
      local.apps = lib.mapAttrs' (
        name: host: lib.nameValuePair "vm-${name}" (mkVmRunner pkgs host)
      ) vzHosts;
    };

  flake.modules.nixos = {

    # --- [VZ]

    modality-vm-vz =
      {
        config,
        lib,
        modulesPath,
        ...
      }:
      let
        inherit (config.local.host) sshPort;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        virtualisation = {
          host.pkgs = withSystem vzSystem ({ pkgs, ... }: pkgs);
          # vz-vm mounts the data disk as a persistent /nix only with the tmpfs store off
          writableStoreUseTmpfs = false;
          vz = {
            nestedVirtualization = true;
            forwardPorts = lib.optional (sshPort != null) {
              host.port = sshPort;
              guest.port = lib.head config.services.openssh.ports;
            };
          };
        };
      };

    # --- [PARALLELS]

    modality-vm-parallels.hardware.parallels.enable = true;

    # --- [QEMU]

    modality-vm-qemu =
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        services.qemuGuest.enable = true;
      };
  };
}
