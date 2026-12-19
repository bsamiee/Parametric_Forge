{
  perSystem = { pkgs, ... }: {
    local.apps.hostinger-refresh = pkgs.writeShellApplication {
      name = "hostinger-refresh";
      runtimeInputs = [
        pkgs.local.hostinger
        pkgs.jq
        pkgs.coreutils
      ];
      text = ''
        inventory=modules/hosts/hostinger.json
        machines=$(hostinger vps virtual-machines list --format json)
        rows=$(jq -e --indent 4 --argjson machines "$machines" '
          map_values(. as $host | first($machines[] | select(
            .id == $host.instance or ($host.instance == null and any(.ipv4[]; .address == $host.address))
          )) // error("Unknown VM at \($host.address)") |
            {instance: .id, address: .ipv4[0].address, ipv6: .ipv6[0].address, firewall: .firewall_group_id})
        ' "$inventory")
        printf '%s\n' "$rows" >"$inventory"
      '';
      meta.description = "Refresh Hostinger addresses and provider IDs";
    };
  };
}
