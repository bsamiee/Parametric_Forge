{
  aspects,
  config,
  inputs,
  lib,
  networkDefaults,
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
        import argparse
        import os
        from pathlib import Path
        import sys

        if not os.environ.get("OP_SERVICE_ACCOUNT_TOKEN"):
            sys.exit("401 unauthorized: missing OP_SERVICE_ACCOUNT_TOKEN")

        parser = argparse.ArgumentParser(prog="op", allow_abbrev=False)
        parser.add_argument("operation", choices=("run",))
        parser.add_argument("--env-file", required=True, type=Path)
        parser.add_argument("--no-masking", action="store_true")
        argv = sys.argv[1:]
        sep = argv.index("--") if "--" in argv else len(argv)
        args = parser.parse_args(argv[:sep])
        cmd = argv[sep + 1 :]
        if not cmd:
            parser.error("missing command after --")

        env = os.environ | {
            key: f"mock_{key.lower()}_value"
            for raw in args.env_file.read_text(encoding="utf-8").splitlines()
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
            network = networkDefaults;
            inherit (flakeConfig.local) users hosts;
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
          host = "demo.example.test";
          allowedClient = "100.64.0.10";
          backend = pkgs.writeTextDir "index.html" "application backend";
          metrics = pkgs.writeTextDir "metrics" "metrics backend";
        in
        mkTest {
          name = "test-traefik-allowlist";
          containers.server = {
            imports = [
              self.nixosModules.traefik
              traefikTestOverrides
            ];
            local.site.network.services.demo.host = host;
            local.routes.demo.subroutes.metrics = {
              paths = [ "/metrics" ];
              allowlist = [ "${allowedClient}/32" ];
            };
            local.ports = {
              "8080" = "demo";
              "8081" = "demo.metrics";
            };
            systemd.services = {
              mock-backend = {
                description = "Minimal HTTP backend for Traefik allowlist test";
                wantedBy = [ "multi-user.target" ];
                serviceConfig.ExecStart = "${python} -m http.server 8080 --bind 127.0.0.1 --directory ${backend}";
              };
              mock-metrics = {
                description = "Minimal HTTP metrics backend for Traefik subroute allowlist test";
                wantedBy = [ "multi-user.target" ];
                serviceConfig.ExecStart = "${python} -m http.server 8081 --bind 127.0.0.1 --directory ${metrics}";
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
                "curl -sS -o /dev/null -w '%{http_code}' --resolve '${host}:80:127.0.0.1' 'http://${host}/' | grep -Ex '30[18]'",
                timeout=30,
            )

            server.wait_until_succeeds(
                "test \"$(curl -fsk --resolve '${host}:443:127.0.0.1' 'https://${host}/')\" = 'application backend'",
                timeout=30,
            )

            denied_code = server.succeed("curl -sk -o /dev/null -w '%{http_code}' --resolve '${host}:443:127.0.0.1' 'https://${host}/metrics'").strip()
            assert denied_code == "403", f"expected 403 on /metrics from loopback, got {denied_code}"

            server.succeed("ip addr add ${allowedClient}/32 dev lo")
            body = server.succeed("curl -fsk --resolve '${host}:443:127.0.0.1' --interface ${allowedClient} 'https://${host}/metrics'").strip()
            assert body == "metrics backend", body
          '';
        };

      test-machine-secrets = mkTest {
        name = "test-machine-secrets";
        containers.machine =
          { config, ... }:
          {
            imports = [ self.nixosModules.secrets ];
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
            self.nixosModules.secrets
            self.nixosModules.traefik
            traefikTestOverrides
            self.nixosModules.docker
            self.nixosModules.postgresql
            self.nixosModules.atuin
            self.nixosModules.nx-cache
          ];
          networking.nftables.enable = true;
          virtualisation.docker = {
            enable = true;
            rootless.enable = true;
          };
          local.postgresql = {
            tunedForRamMB = 1024;
            peerIsolation = true;
          };
          users = {
            users = {
              docker-test = {
                isNormalUser = true;
                uid = 1200;
              };
              otherdb = {
                isSystemUser = true;
                group = "otherdb";
              };
            };
            groups.otherdb = { };
          };
          services.postgresql = {
            dataDir = "/var/lib/pg-test";
            settings = {
              listen_addresses = lib.mkForce "";
              max_connections = "16";
              port = 55432;
              unix_socket_directories = ''"/run/pg test,extra", /run/pg-test'';
              io_method = "io_uring";
            };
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
            ''d "/run/pg test,extra" 0755 postgres postgres - -''
            "d /run/pg-test 0755 postgres postgres - -"
            "d /var/lib/pg-test 0700 postgres postgres - -"
          ];
        };
        testScript =
          { nodes, ... }:
          let
            ports = nodes.server.local.servicePorts;
            pgPort = toString nodes.server.services.postgresql.settings.port;
            pgSocket = nodes.server.local.postgresql.socketDirectory;
            dockerUser = "docker-test";
            dockerRuntime = "/run/user/${toString nodes.server.users.users.${dockerUser}.uid}";
            dockerImage = pkgs.dockerTools.buildLayeredImage {
              name = "http-fixture";
              tag = "test";
              contents = [ pkgs.busybox ];
              extraCommands = ''
                mkdir www
                printf '%s\n' 'Docker bridge' >www/index.html
              '';
              config.Cmd = [
                "/bin/busybox"
                "httpd"
                "-f"
                "-p"
                "8080"
                "-h"
                "/www"
              ];
            };
          in
          ''
            import json
            import shlex

            def sql(user, database, statement):
                return shlex.join(["runuser", "-u", user, "--", "psql", "-h", ${builtins.toJSON pgSocket},
                                   "-p", "${pgPort}", "-d", database, "-XAtwc", statement])

            server.wait_for_unit("multi-user.target")
            server.wait_for_unit("machine-secrets.service")
            server.wait_for_unit("postgresql.target")
            server.wait_for_unit("atuin.service")
            server.wait_for_unit("rustfs.service")
            server.wait_for_unit("rustfs-provision.service")
            server.wait_for_unit("nx-cache.service")
            server.wait_for_unit("traefik.service")

            server.succeed("findmnt -no FSTYPE,OPTIONS /run/secrets | grep -qE '^tmpfs .*noswap'")
            server.succeed("test -S '/run/pg test,extra/.s.PGSQL.${pgPort}'")
            pg_ver = int(server.succeed(sql("postgres", "postgres", "SHOW server_version_num")).strip())
            assert pg_ver // 10000 == 19, f"expected PG 19, got {pg_ver}"
            assert server.succeed(sql("postgres", "postgres", "SHOW io_method")).strip() == "io_uring"
            assert server.succeed(sql("postgres", "postgres", "SHOW data_checksums")).strip() == "on"
            assert server.succeed(sql("postgres", "postgres", "SHOW work_mem")).strip() == "8MB"
            assert server.succeed(sql("atuin", "atuin", "SELECT current_user")).strip() == "atuin"
            assert server.succeed(sql("otherdb", "otherdb", "SELECT current_user")).strip() == "otherdb"
            server.fail(sql("atuin", "otherdb", "SELECT 1"), sql("otherdb", "atuin", "SELECT 1"))

            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.atuin}/healthz").strip() == "200"
            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.storage}/health/ready").strip() == "200"
            assert server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString ports.nx-cache}/health").strip() == "200"
            cache = "http://127.0.0.1:${toString ports.nx-cache}/v1/cache/318788506985000932"
            writer = "Authorization: Bearer mock_secret_nx_cache_service_token_value"
            reader = "Authorization: Bearer mock_secret_nx_cache_read_token_value"
            server.succeed(f"curl -fsS -H '{writer}' -X PUT --data-binary 'cached artifact' '{cache}'")
            server.succeed("systemctl restart rustfs.service")
            server.wait_for_unit("rustfs-provision.service")
            server.wait_for_unit("nx-cache.service")
            assert server.succeed(f"curl -fsS -H '{reader}' '{cache}'").strip() == "cached artifact"
            denied = server.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' -H '{reader}' -X PUT --data-binary 'read only' '{cache}1'")
            assert denied == "403", denied

            server.succeed("docker load --input ${dockerImage}")
            server.succeed("docker run --detach --publish 127.0.0.1:8082:8080 ${dockerImage.imageName}:${dockerImage.imageTag}")
            server.wait_until_succeeds("curl -fsS http://127.0.0.1:8082/ | grep -qx 'Docker bridge'")
            server.succeed("systemctl reload nftables.service")
            server.succeed("curl -fsS http://127.0.0.1:8082/ | grep -qx 'Docker bridge'")
            server.succeed("loginctl enable-linger ${dockerUser}")
            user = "sudo -u ${dockerUser} env XDG_RUNTIME_DIR=${dockerRuntime}"
            rootless = f"{user} DOCKER_HOST=unix://${dockerRuntime}/docker.sock docker"
            server.wait_until_succeeds(f"{user} systemctl --user is-active docker.service")
            security = json.loads(server.succeed(rootless + " info --format '{{json .SecurityOptions}}'"))
            assert "name=rootless" in security, security
            server.succeed(f"{rootless} load --input ${dockerImage}")
            output = server.succeed(
                f"{rootless} run --rm --memory 128m --pids-limit 32 --entrypoint /bin/busybox "
                "${dockerImage.imageName}:${dockerImage.imageTag} cat /www/index.html "
                "/sys/fs/cgroup/memory.max /sys/fs/cgroup/pids.max"
            ).splitlines()
            assert output == ["Docker bridge", "134217728", "32"], output
            server.wait_for_open_port(443)

            ruleset = json.loads(server.succeed("nft -jn list chain inet nixos-fw input-allow"))
            tcp_ports = [
                port
                for entry in ruleset["nftables"]
                for expr in entry.get("rule", {}).get("expr", ())
                if (match := expr.get("match")) and match["left"] == {"payload": {"protocol": "tcp", "field": "dport"}}
                for right in (match["right"],)
                for port in (right.get("set", ()) if isinstance(right, dict) else (right,))
            ]
            assert 443 in tcp_ports and ${pgPort} not in tcp_ports, tcp_ports
            assert not server.succeed("ss -H -ltn 'sport = :${pgPort}'").strip()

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
                genFailUnit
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

            def activation_state():
                return machine.succeed(f"readlink -f {prof} /run/current-system && cat /etc/drill-gen").splitlines()

            # Mirror nixos-install's raw system profile before the first deploy-rs activation.
            machine.succeed(f'nix-env --profile {prof} --set "$(readlink -f /run/current-system)"')
            machine.fail(f"test -e {prof}/deploy-rs-activate")
            installed = activation_state()
            assert installed[0] == installed[1] and installed[2] == "gen0", installed
            magic_out = machine.fail(act("${gen1}", "--magic-rollback"))
            assert "Timeout elapsed for confirmation" in magic_out, f"magicRollback did not time out: {magic_out}"
            assert activation_state() == installed
            machine.succeed("systemctl is-active sshd.service")

            machine.succeed(act("${gen1}"))
            promoted = activation_state()
            assert promoted[0] == "${gen1}" and promoted[2] == "gen1", promoted

            # Wrong-host abort via native system.switch.inhibitors.hostName before mutating /etc
            wrong_out = machine.fail(act("${genWrongHost}"))
            assert "hostName : drill -> wrong-host" in wrong_out, f"expected hostName inhibitor: {wrong_out}"
            assert activation_state() == promoted

            # Missing isolated SSH host key aborts before mutating /etc, then recovers
            machine.succeed("mv /var/lib/ssh/ssh_host_ed25519_key /tmp/ssh_key.bak")
            missing_key = machine.fail(act("${genFailUnit}"))
            assert "aborting switch to prevent sshd lockout" in missing_key, missing_key
            assert activation_state() == promoted
            machine.succeed("mv /tmp/ssh_key.bak /var/lib/ssh/ssh_host_ed25519_key")

            # A failed systemd unit restores the wrapped profile and running configuration.
            fail_out = machine.fail(act("${genFailUnit}"))
            assert "There are changes to critical components of the system:" not in fail_out, f"unexpected inhibitor abort: {fail_out}"
            machine.succeed("journalctl -u drill-boom.service --no-pager | grep -q 'Failed with result'")
            assert activation_state() == promoted
            machine.succeed("test -z \"$(systemctl --failed --no-legend)\"")

            # The postgresqlMajor inhibitor blocks live switch until NIXOS_NO_CHECK=1 overrides it.
            inhibit_out = machine.fail(act("${genInhibit}"))
            assert "postgresqlMajor : 19 -> 20" in inhibit_out, f"expected postgresqlMajor inhibitor: {inhibit_out}"
            assert activation_state() == promoted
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
