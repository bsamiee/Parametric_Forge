{
  config,
  lib,
  portOptions,
  siteOptions,
  ...
}:
let
  inherit (config.local) theme;
  loopback = "127.0.0.1";
  ports = {
    grafana = 3001;
    tailnetOtlp = 4318;
    victoriametrics = 8428;
    victorialogs = 9428;
    victoriatraces = 10428;
  };
  otlpPaths = {
    metrics = "/opentelemetry/v1/metrics";
    logs = "/insert/opentelemetry/v1/logs";
    traces = "/insert/opentelemetry/v1/traces";
  };
  hostMetricsScrapers = isLinux: {
    cpu.metrics."system.cpu.utilization".enabled = true;
    memory.metrics."system.memory.utilization".enabled = true;
    load = { };
    disk = { };
    filesystem = {
      metrics."system.filesystem.utilization".enabled = true;
    }
    // lib.optionalAttrs isLinux { include_virtual_filesystems = false; };
    network = { };
    paging.metrics."system.paging.utilization".enabled = true;
    processes = { };
    system = { };
  };
  osTypeFor =
    platform:
    {
      darwin = "darwin";
      linux = "linux";
    }
    .${platform.parsed.kernel.name};
  tailnetOtlpBase =
    site:
    lib.mapNullable (owner: "https://${site.hosts.${owner}.fqdn}:${toString ports.tailnetOtlp}") (
      site.network.services.otlp.owner or null
    );
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.observability =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
        otlpHost = config.local.site.network.services.otlp.host;
        slice = config.systemd.slices.observability.name;
        vmUrl = "http://${loopback}:${toString ports.victoriametrics}";
        vlUrl = "http://${loopback}:${toString ports.victorialogs}";
        vtUrl = "http://${loopback}:${toString ports.victoriatraces}";
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        dashboards = import ./_dashboards.nix { inherit lib pkgs theme; };

        ensureGrafanaKey = pkgs.writeShellApplication {
          name = "grafana-secret-key";
          runtimeInputs = [ pkgs.coreutils ];
          text = ''
            key=${lib.escapeShellArg grafanaKeyPath}
            [[ -s "$key" ]] || { umask 077; od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$key"; }
          '';
        };

        configureTailscaleServe = pkgs.writeShellApplication {
          name = "observability-tailscale-serve";
          runtimeInputs = [
            config.services.tailscale.package
            pkgs.jq
          ];
          text = ''
            until tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null; do
              sleep 1
            done
            tailscale serve reset
            tailscale serve --bg --yes --https=443 http://${loopback}:${toString ports.grafana}
            tailscale serve --bg --yes --https=${toString ports.tailnetOtlp} --set-path=${otlpPaths.metrics} ${vmUrl}${otlpPaths.metrics}
            tailscale serve --bg --yes --https=${toString ports.tailnetOtlp} --set-path=${otlpPaths.logs} ${vlUrl}${otlpPaths.logs}
            tailscale serve --bg --yes --https=${toString ports.tailnetOtlp} --set-path=${otlpPaths.traces} ${vtUrl}${otlpPaths.traces}
          '';
        };
      in
      {
        imports = [
          portOptions
          siteOptions
        ];

        # --- [PORTS_AND_ROUTES]

        local.ports = {
          ${toString ports.grafana} = "grafana";
          ${toString ports.victoriametrics} = "victoriametrics";
          ${toString ports.victorialogs} = "victorialogs";
          ${toString ports.victoriatraces} = "victoriatraces";
        };
        local.routes = {
          otlp-metrics = {
            host = otlpHost;
            path = otlpPaths.metrics;
            address = loopback;
            port = ports.victoriametrics;
          };
          otlp-logs = {
            host = otlpHost;
            path = otlpPaths.logs;
            address = loopback;
            port = ports.victorialogs;
          };
          otlp-traces = {
            host = otlpHost;
            path = otlpPaths.traces;
            address = loopback;
            port = ports.victoriatraces;
          };
        };

        # --- [VICTORIAMETRICS]

        services.victoriametrics = {
          enable = true;
          listenAddress = "${loopback}:${toString ports.victoriametrics}";
          retentionPeriod = "90d";
          extraOptions = [
            "-opentelemetry.usePrometheusNaming"
            "-opentelemetry.promoteAllResourceAttributes"
            "-memory.allowedBytes=1GiB"
            "-storage.minFreeDiskSpaceBytes=20GiB"
            "-loggerLevel=WARN"
          ];
        };

        # --- [VICTORIALOGS]

        services.victorialogs = {
          enable = true;
          package = pkgs.local.victorialogs;
          listenAddress = "${loopback}:${toString ports.victorialogs}";
          extraOptions = [
            "-retentionPeriod=30d"
            "-retention.maxDiskSpaceUsageBytes=12GiB"
            "-memory.allowedBytes=768MiB"
            "-storage.minFreeDiskSpaceBytes=20GiB"
            "-loggerLevel=WARN"
          ];
        };

        # --- [VICTORIATRACES]

        services.victoriatraces = {
          enable = true;
          listenAddress = "${loopback}:${toString ports.victoriatraces}";
          retentionPeriod = "14d";
          extraOptions = [
            "-retention.maxDiskSpaceUsageBytes=8GiB"
            "-memory.allowedBytes=768MiB"
            "-storage.minFreeDiskSpaceBytes=20GiB"
            "-loggerLevel=WARN"
          ];
        };

        # --- [HOST_TELEMETRY_AGENT]

        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = {
            receivers = {
              hostmetrics = {
                collection_interval = "15s";
                scrapers = hostMetricsScrapers true;
              };
              journald = {
                journalctl_path = lib.getExe' config.systemd.package "journalctl";
                convert_to_semantic_conventions = true;
                priority = "info";
                units = [
                  "atuin.service"
                  "github-runner-unreal.service"
                  "grafana.service"
                  "nx-cache.service"
                  "opentelemetry-collector.service"
                  "traefik.service"
                  "victorialogs.service"
                  "victoriametrics.service"
                  "victoriatraces.service"
                ];
              };
            };
            processors = {
              memory_limiter = {
                check_interval = "5s";
                limit_mib = 128;
                spike_limit_mib = 32;
              };
              resource.attributes = [
                {
                  key = "host.name";
                  value = host.name;
                  action = "upsert";
                }
                {
                  key = "os.type";
                  value = osTypeFor pkgs.stdenv.hostPlatform;
                  action = "upsert";
                }
                {
                  key = "host.arch";
                  value = pkgs.stdenv.hostPlatform.go.GOARCH;
                  action = "upsert";
                }
              ];
              batch = {
                send_batch_size = 512;
                timeout = "5s";
              };
            };
            exporters = {
              "otlphttp/metrics" = {
                metrics_endpoint = "${vmUrl}${otlpPaths.metrics}";
                compression = "gzip";
              };
              "otlphttp/logs" = {
                logs_endpoint = "${vlUrl}${otlpPaths.logs}";
                compression = "gzip";
                headers."VL-Stream-Fields" = "service.name,host.name,journald._SYSTEMD_UNIT";
              };
            };
            service = {
              telemetry.logs.level = "warn";
              pipelines = {
                metrics = {
                  receivers = [ "hostmetrics" ];
                  processors = [
                    "memory_limiter"
                    "resource"
                    "batch"
                  ];
                  exporters = [ "otlphttp/metrics" ];
                };
                logs = {
                  receivers = [ "journald" ];
                  processors = [
                    "memory_limiter"
                    "resource"
                    "batch"
                  ];
                  exporters = [ "otlphttp/logs" ];
                };
              };
            };
          };
        };

        # --- [GRAFANA]

        services.grafana = {
          enable = true;
          declarativePlugins = with pkgs.grafanaPlugins; [
            grafana-exploretraces-app
            grafana-metricsdrilldown-app
            prometheus
            tempo
            victoriametrics-logs-datasource
            victoriametrics-metrics-datasource
          ];
          settings = {
            server = {
              http_addr = loopback;
              http_port = ports.grafana;
              domain = host.fqdn;
              root_url = "https://${host.fqdn}/";
              enable_gzip = true;
            };
            database = {
              type = "sqlite3";
              wal = true;
              cache_mode = "shared";
            };
            "auth.anonymous" = {
              enabled = true;
              org_name = "Main Org.";
              org_role = "Admin";
            };
            auth = {
              disable_login_form = true;
              disable_signout_menu = true;
            };
            "auth.basic".enabled = false;
            users = {
              default_theme = theme.polarity;
              home_page = "/d/nx-cache";
              allow_sign_up = false;
              allow_org_create = false;
            };
            security = {
              disable_initial_admin_creation = true;
              cookie_secure = true;
              secret_key = "$__file{${grafanaKeyPath}}";
            };
            analytics = {
              reporting_enabled = false;
              check_for_updates = false;
              feedback_links_enabled = false;
            };
          };
          provision = {
            enable = true;
            datasources.settings = {
              apiVersion = 1;
              prune = true;
              datasources = [
                {
                  name = "VictoriaMetrics";
                  uid = "victoriametrics";
                  type = "victoriametrics-metrics-datasource";
                  url = vmUrl;
                  isDefault = true;
                  jsonData = {
                    timeInterval = "15s";
                    exemplarTraceIdDestinations = [
                      {
                        name = "trace_id";
                        datasourceUid = "victoriatraces";
                      }
                    ];
                  };
                }
                {
                  name = "VictoriaLogs";
                  uid = "victorialogs";
                  type = "victoriametrics-logs-datasource";
                  url = vlUrl;
                  jsonData.otelPreset = {
                    enabled = true;
                    tracesDatasourceUid = "victoriatraces";
                  };
                }
                {
                  name = "VictoriaTraces";
                  uid = "victoriatraces";
                  type = "tempo";
                  url = "${vtUrl}/select/tempo";
                  jsonData.tracesToLogsV2 = {
                    datasourceUid = "victorialogs";
                    spanStartTimeShift = "-1m";
                    spanEndTimeShift = "1m";
                  };
                }
                {
                  name = "Prometheus";
                  uid = "prometheus";
                  type = "prometheus";
                  url = "${vmUrl}/prometheus";
                  jsonData = {
                    timeInterval = "15s";
                    exemplarTraceIdDestinations = [
                      {
                        name = "trace_id";
                        datasourceUid = "victoriatraces";
                      }
                    ];
                  };
                }
              ];
            };
            dashboards.settings = {
              apiVersion = 1;
              providers = [
                {
                  name = "observability";
                  type = "file";
                  disableDeletion = true;
                  allowUiUpdates = false;
                  options = {
                    path = dashboards;
                    foldersFromFilesStructure = true;
                  };
                }
              ];
            };
          };
        };

        # --- [SYSTEMD]

        systemd = {
          slices.observability.sliceConfig = lib.mapAttrs (_: lib.mkDefault) {
            MemoryHigh = "10%";
            MemoryMax = "15%";
            CPUWeight = 50;
            IOWeight = 50;
          };
          services = {
            victoriametrics = {
              environment.GOMEMLIMIT = "1152MiB";
              serviceConfig = {
                Slice = slice;
                MemoryMax = lib.mkDefault "1536M";
              };
            };
            victorialogs = {
              environment.GOMEMLIMIT = "768MiB";
              serviceConfig = {
                Slice = slice;
                MemoryMax = lib.mkDefault "1G";
              };
            };
            victoriatraces = {
              environment.GOMEMLIMIT = "768MiB";
              serviceConfig = {
                Slice = slice;
                MemoryMax = lib.mkDefault "1G";
              };
            };
            opentelemetry-collector = {
              after = [
                "victorialogs.service"
                "victoriametrics.service"
              ];
              wants = [
                "victorialogs.service"
                "victoriametrics.service"
              ];
              serviceConfig = {
                Slice = slice;
                MemoryMax = lib.mkDefault "256M";
              };
            };
            grafana = {
              after = [
                "victorialogs.service"
                "victoriametrics.service"
                "victoriatraces.service"
              ];
              wants = [
                "victorialogs.service"
                "victoriametrics.service"
                "victoriatraces.service"
              ];
              serviceConfig = {
                Slice = slice;
                ExecStartPre = lib.mkBefore [ (lib.getExe ensureGrafanaKey) ];
                MemoryMax = lib.mkDefault "768M";
              };
            };
            observability-tailscale-serve = lib.mkIf config.services.tailscale.enable {
              description = "Configure Tailscale Serve for Grafana and direct OTLP endpoints";
              wantedBy = [ "multi-user.target" ];
              after = [
                "network-online.target"
                "tailscaled.service"
              ];
              wants = [
                "network-online.target"
                "tailscaled.service"
              ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe configureTailscaleServe;
              };
            };
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager = {
      base =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          inherit (config.local) host site;
          base = tailnetOtlpBase site;
          resourceAttributes = lib.concatStringsSep "," [
            "host.name=${host.name}"
            "os.type=${osTypeFor pkgs.stdenv.hostPlatform}"
            "host.arch=${pkgs.stdenv.hostPlatform.go.GOARCH}"
          ];
        in
        {
          imports = [ siteOptions ];

          # --- [SESSION_VARIABLES]

          home.sessionVariables = lib.mkIf (base != null) {
            OTEL_EXPORTER_OTLP_METRICS_ENDPOINT = "${base}${otlpPaths.metrics}";
            OTEL_EXPORTER_OTLP_LOGS_ENDPOINT = "${base}${otlpPaths.logs}";
            OTEL_EXPORTER_OTLP_TRACES_ENDPOINT = "${base}${otlpPaths.traces}";
            OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
            OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE = "delta";
            OTEL_RESOURCE_ATTRIBUTES = resourceAttributes;
          };
        };

      darwin =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          inherit (config.local) host site;
          base = tailnetOtlpBase site;
          collectorConfig = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" {
            receivers.hostmetrics = {
              collection_interval = "15s";
              scrapers = hostMetricsScrapers false;
            };
            processors = {
              memory_limiter = {
                check_interval = "5s";
                limit_mib = 128;
                spike_limit_mib = 32;
              };
              resource.attributes = [
                {
                  key = "host.name";
                  value = host.name;
                  action = "upsert";
                }
                {
                  key = "os.type";
                  value = osTypeFor pkgs.stdenv.hostPlatform;
                  action = "upsert";
                }
                {
                  key = "host.arch";
                  value = pkgs.stdenv.hostPlatform.go.GOARCH;
                  action = "upsert";
                }
              ];
              batch = {
                send_batch_size = 512;
                timeout = "5s";
              };
            };
            exporters.otlphttp = {
              metrics_endpoint = "${base}${otlpPaths.metrics}";
              compression = "gzip";
              retry_on_failure.enabled = true;
            };
            service = {
              telemetry.logs.level = "warn";
              pipelines.metrics = {
                receivers = [ "hostmetrics" ];
                processors = [
                  "memory_limiter"
                  "resource"
                  "batch"
                ];
                exporters = [ "otlphttp" ];
              };
            };
          };
        in
        lib.mkIf (base != null) {

          # --- [LAUNCHD]

          launchd.agents.otelcol = {
            enable = true;
            config = {
              ProgramArguments = [
                (lib.getExe pkgs.local.opentelemetry-collector-contrib)
                "--config=file:${collectorConfig}"
              ];
              KeepAlive = true;
              RunAtLoad = true;
            };
          };
        };
    };
  };
}
