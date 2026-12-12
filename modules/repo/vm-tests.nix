{
  aspects,
  config,
  inputs,
  lib,
  pythonFor,
  self,
  siteOptions,
  ...
}:
let
  flakeConfig = config;
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, system, ... }:
    let

      python = lib.getExe (pythonFor pkgs);

      # --- [MOCK_OP] --------------------------------------------------------------------

      mockOp = pkgs.writeScriptBin "op" ''
        #!${python}
        import itertools
        import os
        from pathlib import Path
        import sys

        if not os.environ.get("OP_SERVICE_ACCOUNT_TOKEN"):
            sys.exit("401 unauthorized: missing OP_SERVICE_ACCOUNT_TOKEN")

        args = sys.argv[1:]
        if not args or args[0] != "run" or "--" not in args:
            sys.stderr.write(f"mock-op: unsupported command: {args}\n")
            sys.exit(2)

        sep = args.index("--")
        flags, cmd = args[1:sep], args[sep + 1 :]
        env_file = next((val for flag, val in itertools.pairwise(flags) if flag == "--env-file"), None)
        if not env_file or not cmd:
            sys.stderr.write("mock-op: missing --env-file or command\n")
            sys.exit(2)

        env = os.environ | {
            key: f"mock_{key.lower()}_value"
            for raw in Path(env_file).read_text(encoding="utf-8").splitlines()
            if (line := raw.strip()) and not line.startswith("#") and (parts := line.partition("="))[1] and (key := parts[0])
        }
        os.execvpe(cmd[0], cmd, env)
      '';

      testPkgs = pkgs.extend (_: _: { _1password-cli = mockOp; });

      # --- [TEST_HARNESS] ---------------------------------------------------------------

      commonSiteModule = {
        key = "vm-tests-common-site";
        imports = [ siteOptions ];
        options.local.user = lib.mkOption { type = lib.types.raw; };
        config = {
          local.site = {
            inherit (flakeConfig.local) network users hosts;
            applications = flakeConfig.local.applications or { };
          };
          local.user = lib.head (lib.attrValues flakeConfig.local.users);
        };
      };

      traefikTestOverrides = {
        key = "vm-tests-traefik-overrides";
        local.traefik.acme = false;
      };

      mkTest =
        args:
        testPkgs.testers.runNixOSTest (
          {
            globalTimeout = 10 * 60;
            extraDriverArgs = [
              "--junit-xml"
              "junit.xml"
            ];
            qemu.forceAccel = true;
            defaults = {
              imports = [
                "${inputs.nixpkgs}/nixos/modules/profiles/minimal.nix"
                commonSiteModule
              ];
              networking.useNetworkd = true;
              nix.registry = lib.mkForce { };
              environment.systemPackages = [ pkgs.curl ];
            };
            containerDefaults = {
              systemd.services.nix-daemon.serviceConfig.CPUSchedulingPolicy = lib.mkForce "";
              systemd.services.suid-sgid-wrappers.enable = false;
              networking.resolvconf.enable = false;
              programs.ssh.systemd-ssh-proxy.enable = false;
              networking.useHostResolvConf = lib.mkForce false;
            };
            nodeDefaults.virtualisation = {
              graphics = false;
              cores = 2;
              memorySize = 2048;
            };
          }
          // args
        );

      # --- [TIER_1_CONTAINERS] ----------------------------------------------------------

      test-traefik-allowlist =
        let
          host = flakeConfig.local.network.services.atuin.host;
        in
        mkTest {
          name = "test-traefik-allowlist";
          containers.server = {
            imports = [
              self.nixosModules.systemd-hardening
              self.nixosModules.traefik
              traefikTestOverrides
            ];
            local.routes.atuin = {
              port = 8080;
              subroutes.metrics = {
                port = 8081;
                paths = [ "/metrics" ];
                allowlist = flakeConfig.local.network.tailnet.cidrs;
              };
            };
            systemd.services = {
              mock-backend = {
                description = "Minimal HTTP backend for Traefik allowlist test";
                wantedBy = [ "multi-user.target" ];
                serviceConfig.ExecStart = "${python} -m http.server 8080 --bind 127.0.0.1";
              };
              mock-metrics = {
                description = "Minimal HTTP metrics backend for Traefik subroute allowlist test";
                wantedBy = [ "multi-user.target" ];
                serviceConfig.ExecStart = "${python} -m http.server 8081 --bind 127.0.0.1";
              };
            };
          };
          testScript = ''
            server.wait_for_unit("traefik.service")
            server.wait_for_unit("mock-backend.service")
            server.wait_for_unit("mock-metrics.service")
            server.wait_for_open_port(80)
            server.wait_for_open_port(443)
            server.wait_for_open_port(8080)
            server.wait_for_open_port(8081)

            server.wait_until_succeeds(
                "code=$(curl -s -o /dev/null -w '%{http_code}' --resolve '${host}:80:127.0.0.1' 'http://${host}/') && [ \"$code\" = 301 -o \"$code\" = 308 ]",
                timeout=30,
            )

            server.wait_until_succeeds(
                "test \"$(curl -sk -o /dev/null -w '%{http_code}' --resolve '${host}:443:127.0.0.1' 'https://${host}/')\" = 200",
                timeout=30,
            )

            denied_code = server.succeed("curl -sk -o /dev/null -w '%{http_code}' --resolve '${host}:443:127.0.0.1' 'https://${host}/metrics'").strip()
            assert denied_code == "403", f"expected 403 on /metrics from loopback, got {denied_code}"

            server.succeed("ip addr add 100.64.0.10/32 dev lo")
            allowed_code = server.succeed("curl -sk -o /dev/null -w '%{http_code}' --resolve '${host}:443:127.0.0.1' --interface 100.64.0.10 'https://${host}/metrics'").strip()
            assert allowed_code in ("200", "404"), f"expected 200/404 on /metrics from tailnet IP, got {allowed_code}"
          '';
        };

      test-machine-secrets = mkTest {
        name = "test-machine-secrets";
        containers.machine =
          { config, ... }:
          {
            imports = [
              self.nixosModules.systemd-hardening
              self.nixosModules.secrets
            ];
            local.machineSecrets = {
              secrets.api-token = {
                ref = "op://Test/API/token";
                services = [ "dummy-consumer" ];
              };
              templates."app.env" = {
                services = [ "dummy-consumer" ];
                content = ''
                  TOKEN=${config.local.machineSecrets.placeholder.api-token}
                '';
              };
            };
            systemd.services.dummy-consumer = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe' pkgs.coreutils "true";
              };
            };
          };
        testScript = ''
          machine.wait_for_unit("multi-user.target")
          machine.succeed("systemctl is-active nix-daemon.socket")
          assert machine.execute("systemctl is-active machine-secrets.service")[1].strip() == "inactive"
          assert machine.execute("systemctl is-active dummy-consumer.service")[1].strip() == "inactive"

          machine.succeed("install -d -m 0700 /var/lib/secrets && printf 'ops_test_token' >/var/lib/secrets/op-service-account && chmod 0400 /var/lib/secrets/op-service-account")
          machine.succeed("systemctl start machine-secrets.service")
          machine.succeed("systemctl start dummy-consumer.service")

          assert machine.succeed("stat -c '%a' /run/secrets").strip() == "751"
          assert machine.succeed("stat -c '%a' /run/secrets/api-token").strip() == "400"
          machine.succeed("grep -qx 'TOKEN=mock_secret_api_token_value' /run/secrets/app.env")

          inv1 = machine.succeed("systemctl show -p InvocationID --value dummy-consumer.service").strip()
          machine.succeed("printf 'TOKEN=stale\n' >/run/secrets/app.env")
          rc, reload_out = machine.execute("systemctl reload machine-secrets.service")
          assert rc == 0, f"reload failed ({rc}): {reload_out}\n" + machine.succeed("journalctl -u machine-secrets.service --no-pager")
          machine.succeed("grep -qx 'TOKEN=mock_secret_api_token_value' /run/secrets/app.env")
          machine.wait_until_succeeds(
              f"test \"$(systemctl is-active dummy-consumer.service)\" = active && test \"$(systemctl show -p InvocationID --value dummy-consumer.service)\" != {inv1}"
          )
        '';
      };

      # --- [TIER_2_KVM] -----------------------------------------------------------------

      vm-test-service-stack = mkTest {
        name = "vm-test-service-stack";
        nodes.server = {
          imports = [
            self.nixosModules.systemd-hardening
            self.nixosModules.secrets
            self.nixosModules.traefik
            traefikTestOverrides
            self.nixosModules.postgresql
            self.nixosModules.atuin
            self.nixosModules.rustfs
            self.nixosModules.nx-cache
          ];
          networking.nftables.enable = true;
          local.postgresql = {
            profile = "minimal";
            backup.enable = false;
          };
          users = {
            users.otherdb = {
              isSystemUser = true;
              group = "otherdb";
            };
            groups.otherdb = { };
          };
          services.postgresql = {
            ensureDatabases = [ "otherdb" ];
            ensureUsers = [
              {
                name = "otherdb";
                ensureDBOwnership = true;
              }
            ];
          };
          systemd.tmpfiles.rules = [
            "f /var/lib/secrets/op-service-account 0400 root root - ops_test_token"
          ];
        };
        testScript =
          { nodes, ... }:
          let
            ports = nodes.server.local.servicePorts;
            pgPort = toString (nodes.server.services.postgresql.settings.port or 5432);
          in
          ''
            server.wait_for_unit("multi-user.target")
            server.wait_for_unit("machine-secrets.service")
            server.wait_for_unit("postgresql.target")
            server.wait_for_unit("atuin.service")
            server.wait_for_unit("rustfs.service")
            server.wait_for_unit("rustfs-provision.service")
            server.wait_for_unit("nx-cache.service")
            server.wait_for_unit("traefik.service")

            server.succeed("findmnt -no FSTYPE,OPTIONS /run/secrets | grep -qE '^tmpfs .*noswap'")
            pg_ver = int(server.succeed("su -s /bin/sh postgres -c 'psql -Atc \"SHOW server_version_num\"'").strip())
            assert pg_ver >= 190000, f"expected PG 19+, got {pg_ver}"
            server.succeed("su -s /bin/sh postgres -c 'psql -Atc \"SHOW io_method\"' | grep -qx io_uring")
            server.succeed("su -s /bin/sh postgres -c 'psql -Atc \"SHOW data_checksums\"' | grep -qx on")
            server.fail("su -s /bin/sh otherdb -c 'psql -d atuin -Atc \"SELECT 1\"'")

            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.atuin}/healthz").strip() == "200"
            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.storage}/health/ready").strip() == "200"
            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.nx-cache}/health").strip() == "200"
            server.wait_for_open_port(443)

            ruleset = server.succeed("nft list ruleset")
            assert "443" in ruleset, f"expected port 443 in nft ruleset: {ruleset}"
            assert "${pgPort}" not in ruleset, f"unexpected port ${pgPort} in nft ruleset: {ruleset}"

            server.succeed("${lib.getExe nodes.server.local.systemd.securityAudit}")
          '';
      };

      vm-test-deploy-rollback =
        let
          deployLib =
            (inputs.deploy-rs.overlays.default (pkgs // { deploy-rs.deploy-rs = pkgs.local.deploy-rs; }) pkgs)
            .deploy-rs.lib;
          drillHost = flakeConfig.local.probes.vps // {
            name = "drill";
            hostName = "drill";
            deploy = false;
          };
          drillBase = {
            imports = [
              commonSiteModule
              aspects.generic.base
              self.nixosModules.base
              self.nixosModules.role-server
            ];
            options.local.host = lib.mkOption { type = lib.types.raw; };
            config = {
              local.host = drillHost;
              networking.hostName = "drill";
              system.stateVersion = "27.05";
              system.switch.enable = lib.mkForce true;
              systemd.services.backdoor = {
                restartIfChanged = false;
                stopIfChanged = false;
              };
              networking.useNetworkd = true;
              nix.registry = lib.mkForce { };
              environment.systemPackages = [ pkgs.curl ];
              system.switch.inhibitors.postgresqlMajor = lib.mkDefault "19";
              nix.settings = {
                min-free = lib.mkForce 0;
                max-free = lib.mkForce 0;
              };
              services.harmonia.gc.enable = lib.mkForce false;
              services.angrr.enable = lib.mkForce false;
            };
          };
          mkGen =
            extra:
            deployLib.activate.nixos (
              inputs.nixpkgs.lib.nixosSystem {
                inherit system;
                modules = [
                  "${inputs.nixpkgs}/nixos/lib/testing/nixos-test-base.nix"
                  "${inputs.nixpkgs}/nixos/modules/virtualisation/qemu-vm.nix"
                  "${inputs.nixpkgs}/nixos/modules/profiles/minimal.nix"
                  { nixpkgs.pkgs = testPkgs; }
                  drillBase
                  {
                    boot.loader.grub.enable = lib.mkForce false;
                    fileSystems."/" = {
                      device = lib.mkDefault "/dev/vda";
                      fsType = lib.mkDefault "ext4";
                    };
                    virtualisation = {
                      graphics = false;
                      cores = 2;
                      memorySize = lib.mkForce 1024;
                      qemu.forceAccel = true;
                    };
                    environment.etc."drill-gen".text = lib.mkDefault "gen1";
                  }
                  extra
                ];
              }
            );
          gen1 = mkGen { };
          gen2 = mkGen { environment.etc."drill-gen".text = lib.mkForce "gen2"; };
          genFailUnit = mkGen {
            environment.etc."drill-gen".text = lib.mkForce "gen-fail";
            systemd.services.drill-boom = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                Type = "oneshot";
                ExecStart = "/bin/sh -c 'exit 1'";
              };
            };
          };
          genMagic = mkGen { environment.etc."drill-gen".text = lib.mkForce "gen-magic"; };
          genInhibit = mkGen {
            environment.etc."drill-gen".text = lib.mkForce "gen-inhibit";
            system.switch.inhibitors.postgresqlMajor = lib.mkForce "20";
          };
          genWrongHost = mkGen { networking.hostName = lib.mkForce "wrong-host"; };
        in
        mkTest {
          name = "vm-test-deploy-rollback";
          nodes.machine = {
            imports = [ drillBase ];
            environment.etc."drill-gen".text = "gen0";
            virtualisation = {
              memorySize = lib.mkForce 1024;
              additionalPaths = [
                gen1
                gen2
                genFailUnit
                genMagic
                genInhibit
                genWrongHost
              ];
            };
          };
          testScript = ''
            machine.wait_for_unit("multi-user.target")
            machine.wait_for_unit("sshd.service")
            machine.succeed("test -s /var/lib/ssh/ssh_host_ed25519_key")
            prof = "/nix/var/nix/profiles/system"

            def act(g, extra=""):
                return f"{g}/activate-rs --no-emoji activate {g} --profile-path {prof} --temp-path /tmp --confirm-timeout 3 --auto-rollback {extra} 2>&1"

            # 1. Clean live switch gen1 -> gen2 on nixos-init + immutable /etc
            machine.succeed(act("${gen1}"))
            machine.succeed("grep -qx gen1 /etc/drill-gen")
            machine.succeed(act("${gen2}"))
            machine.succeed("grep -qx gen2 /etc/drill-gen")

            # 2. Wrong-host abort via native system.switch.inhibitors.hostName before mutating /etc
            wrong_out = machine.fail(act("${genWrongHost}"))
            assert "hostName : drill -> wrong-host" in wrong_out, f"expected hostName inhibitor: {wrong_out}"
            machine.succeed("grep -qx gen2 /etc/drill-gen")

            # 3. Missing isolated SSH host key (sshHostKeyPresent) aborts before mutating /etc, then recovers
            machine.succeed("mv /var/lib/ssh/ssh_host_ed25519_key /tmp/ssh_key.bak")
            machine.fail(act("${gen1}"))
            machine.succeed("grep -qx gen2 /etc/drill-gen")
            machine.succeed("mv /tmp/ssh_key.bak /var/lib/ssh/ssh_host_ed25519_key")

            # 4. Failed systemd unit (exit 4, "19" -> "19") triggers activate-rs autoRollback back to gen2
            fail_out = machine.fail(act("${genFailUnit}"))
            assert "There are changes to critical components of the system:" not in fail_out, f"unexpected inhibitor abort: {fail_out}"
            machine.succeed("journalctl -u drill-boom.service --no-pager | grep -q 'Failed with result'")
            machine.succeed("grep -qx gen2 /etc/drill-gen")
            machine.succeed("test -z \"$(systemctl --failed --no-legend)\"")

            # 5. Unconfirmed magicRollback canary ("19" -> "19") expires after 3s and reverts to gen2
            magic_out = machine.fail(act("${genMagic}", "--magic-rollback"))
            assert "There are changes to critical components of the system:" not in magic_out, f"unexpected inhibitor abort: {magic_out}"
            assert "Timeout elapsed for confirmation" in magic_out, f"magicRollback did not time out: {magic_out}"
            machine.succeed("grep -qx gen2 /etc/drill-gen")

            # 6. postgresqlMajor inhibitor ("19" -> "20") blocks live switch; NIXOS_NO_CHECK=1 overrides
            inhibit_out = machine.fail(act("${genInhibit}"))
            assert "postgresqlMajor : 19 -> 20" in inhibit_out, f"expected postgresqlMajor inhibitor: {inhibit_out}"
            machine.succeed("grep -qx gen2 /etc/drill-gen")
            machine.succeed(f"NIXOS_NO_CHECK=1 {act('${genInhibit}')}")
            machine.succeed("grep -qx gen-inhibit /etc/drill-gen")
          '';
        };
    in
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux (
        {
          inherit
            test-traefik-allowlist
            test-machine-secrets
            ;
        }
        // lib.optionalAttrs (system == "x86_64-linux") {
          inherit
            vm-test-service-stack
            vm-test-deploy-rollback
            ;
        }
      );
    };
}
