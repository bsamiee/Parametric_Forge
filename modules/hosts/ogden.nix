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
    threads = 32;
    cores = 7;
    jobs = 4;
    builder.speedFactor = 8;
    sandboxes.account.defaults = {
      machine = "large";
      lease_minutes = 30;
      idle_minutes = 30;
      starts_per_hour = 260;
      spares = 4;
      min_thread_mib_per_second = 1536;
    };
    os = [
      {
        boot.kernelModules = [ "kvm-amd" ];
        nix.settings = {
          min-free = "100G";
          max-free = "200G";
        };
        hardware.cpu.amd.updateMicrocode = true;
        local.t3.settings.disabledAgentMcpServers.value = [
          "plugin:adobe:atelier"
          "plugin:blender:blender"
          "plugin:blender:mcp-for-blender"
          "plugin:cpp:unreal-mcp"
          "plugin:media:voicebox"
          "plugin:rhino:rhino-mcp-platform"
          "plugin:tool:airtable"
          "plugin:tool:parallels"
          "plugin:tool:rasad"
          "plugin:tool:raycast"
        ];
      }
    ];
  };
}
