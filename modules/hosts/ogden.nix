{

  # --- [OGDEN] --------------------------------------------------------------------------

  local.hosts.ogden = {
    system = "x86_64-linux";
    modality = "bare-metal";
    roles = [
      "server"
      "agent-host"
    ];
    stateVersion = "27.05";
    activate = true;
    install = {
      disk = "/dev/disk/by-id/nvme-MZXLR960HBHQ-000H3_S6C7NA0R700763";
      homeDisk = "/dev/disk/by-id/nvme-MZXLR960HBHQ-000H3_S6C7NE0R601506";
    };
    uplink = {
      interface = "enp1s0f0";
      addresses = [ "173.231.61.218/29" ];
      gateways = [ "173.231.61.217" ];
    };
    cores = 8;
    jobs = 4;
    builder.speedFactor = 8;
    sandboxes.account.defaults.max_sandboxes = 48;
    os = [
      {
        boot.kernelModules = [ "kvm-amd" ];
        hardware.cpu.amd.updateMicrocode = true;
      }
    ];
  };
}
