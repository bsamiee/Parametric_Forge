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
  otlpPaths = {
    metrics = "/opentelemetry/v1/metrics";
    logs = "/insert/opentelemetry/v1/logs";
    traces = "/insert/opentelemetry/v1/traces";
  };
  portOf = address: lib.last (lib.splitString ":" address);
  hostAttributes = host: platform: {
    "host.name" = host.name;
    "os.type" = platform.parsed.kernel.name;
    "host.arch" = platform.go.GOARCH;
  };
  hostMetricsScrapers = lib.genAttrs [
    "cpu"
    "disk"
    "filesystem"
    "load"
    "memory"
    "network"
    "paging"
    "processes"
    "system"
  ] (_: { });
  mkHostAgent =
    {
      host,
      platform,
      metricsEndpoint,
      logsEndpoint ? null,
      journalctlPath ? null,
    }:
    let
      attributes = hostAttributes host platform;
      hasLogs = logsEndpoint != null && journalctlPath != null;
    in
    {
      receivers = {
        host_metrics.scrapers = hostMetricsScrapers;
      }
      // lib.optionalAttrs hasLogs {
        journald = {
          journalctl_path = journalctlPath;
          convert_to_semantic_conventions = true;
        };
      };
      processors.resource.attributes = lib.mapAttrsToList (key: value: {
        inherit key value;
        action = "upsert";
      }) attributes;
      exporters = {
        "otlp_http/metrics".metrics_endpoint = metricsEndpoint;
      }
      // lib.optionalAttrs hasLogs {
        "otlp_http/logs" = {
          logs_endpoint = logsEndpoint;
          headers."VL-Stream-Fields" = "service.name,host.name,journald._SYSTEMD_UNIT";
        };
      };
      service = {
        telemetry = {
          resource = attributes;
          metrics.readers = [
            {
              periodic.exporter.otlp = {
                protocol = "http/protobuf";
                endpoint = metricsEndpoint;
              };
            }
          ];
        };
        pipelines = {
          metrics = {
            receivers = [ "host_metrics" ];
            processors = [ "resource" ];
            exporters = [ "otlp_http/metrics" ];
          };
        }
        // lib.optionalAttrs hasLogs {
          logs = {
            receivers = [ "journald" ];
            processors = [ "resource" ];
            exporters = [ "otlp_http/logs" ];
          };
        };
      };
    };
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
        inherit (config.local) host servicePorts;
        inherit (config.local.site.network.tailnet) magicDnsSuffix;
        vmUrl = "http://${loopback}:${toString servicePorts.victoriametrics}";
        vlUrl = "http://${loopback}:${toString servicePorts.victorialogs}";
        vtUrl = "http://${loopback}:${toString servicePorts.victoriatraces}";
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        victoriaServices = [
          "victoriametrics"
          "victorialogs"
          "victoriatraces"
        ];
        pushMetrics = job: [
          "-pushmetrics.url=${vmUrl}/api/v1/import/prometheus"
          ''-pushmetrics.extraLabel=job="${job}",instance="${host.name}"''
        ];
        dashboards = pkgs.runCommandLocal "grafana-dashboards" { } (
          lib.concatMapStringsSep "\n" (
            name:
            ''install -Dm644 ${
              config.services.${name}.package.src
            }/dashboards/vm/${name}.json "$out/${name}.json"''
          ) victoriaServices
        );
        ensureGrafanaKey = pkgs.writeShellApplication {
          name = "grafana-secret-key";
          runtimeInputs = [ pkgs.coreutils ];
          text = ''
            key=${lib.escapeShellArg grafanaKeyPath}
            [[ -s "$key" ]] || { umask 077; od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$key"; }
          '';
        };
      in
      {
        imports = [
          portOptions
          siteOptions
        ];

        # --- [PORTS_AND_SERVICES]

        local.ports = {
          ${toString config.services.grafana.settings.server.http_port} = "grafana";
          ${portOf config.services.victoriametrics.listenAddress} = "victoriametrics";
          ${portOf config.services.victorialogs.listenAddress} = "victorialogs";
          ${portOf config.services.victoriatraces.listenAddress} = "victoriatraces";
        };
        local.tailscale.services = lib.genAttrs ([ "grafana" ] ++ victoriaServices) (name: {
          endpoints."tcp:443" = "tls-terminated-tcp://${loopback}:${toString servicePorts.${name}}";
        });

        # --- [VICTORIAMETRICS]

        services.victoriametrics = {
          enable = true;
          listenAddress = "${loopback}:8428";
          extraOptions = pushMetrics "victoriametrics";
        };

        # --- [VICTORIALOGS]

        services.victorialogs = {
          enable = true;
          package = pkgs.local.victorialogs;
          listenAddress = "${loopback}:9428";
          extraOptions = pushMetrics "victorialogs";
        };

        # --- [VICTORIATRACES]

        services.victoriatraces = {
          enable = true;
          listenAddress = "${loopback}:10428";
          extraOptions = pushMetrics "victoriatraces";
        };

        # --- [HOST_TELEMETRY_AGENT]

        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = mkHostAgent {
            inherit host;
            platform = pkgs.stdenv.hostPlatform;
            metricsEndpoint = "${vmUrl}${otlpPaths.metrics}";
            logsEndpoint = "${vlUrl}${otlpPaths.logs}";
            journalctlPath = lib.getExe' config.systemd.package "journalctl";
          };
        };

        # --- [GRAFANA]

        services.grafana = {
          enable = true;
          declarativePlugins = with pkgs.grafanaPlugins; [
            jaeger
            victoriametrics-logs-datasource
            victoriametrics-metrics-datasource
          ];
          settings = {
            server = {
              http_port = 3001;
            }
            // lib.optionalAttrs (magicDnsSuffix != null) {
              domain = "grafana.${magicDnsSuffix}";
              root_url = "https://grafana.${magicDnsSuffix}/";
            };
            "auth.anonymous" = {
              enabled = true;
              org_role = "Admin";
            };
            auth = {
              disable_login_form = true;
              disable_signout_menu = true;
            };
            "auth.basic".enabled = false;
            users.default_theme = theme.polarity;
            security = {
              disable_initial_admin_creation = true;
              cookie_secure = magicDnsSuffix != null;
              secret_key = "$__file{${grafanaKeyPath}}";
            };
          };
          provision = {
            enable = true;
            datasources.settings = {
              prune = true;
              datasources = [
                {
                  name = "VictoriaMetrics";
                  uid = "victoriametrics";
                  type = "victoriametrics-metrics-datasource";
                  url = vmUrl;
                  isDefault = true;
                  jsonData.exemplarTraceIdDestinations = [
                    {
                      name = "trace_id";
                      datasourceUid = "victoriatraces";
                    }
                  ];
                }
                {
                  name = "VictoriaLogs";
                  uid = "victorialogs";
                  type = "victoriametrics-logs-datasource";
                  url = vlUrl;
                  jsonData.otelPreset = {
                    enabled = true;
                    tracesDatasourceUid = "victoriatraces";
                    detection = {
                      traceIdField = "trace_id";
                      severity = {
                        field = "severity_text";
                        valueCase = "string";
                        source = "manual";
                      };
                    };
                  };
                }
                {
                  name = "VictoriaTraces";
                  uid = "victoriatraces";
                  type = "jaeger";
                  url = "${vtUrl}/select/jaeger";
                  jsonData.tracesToLogsV2 = {
                    datasourceUid = "victorialogs";
                    customQuery = true;
                    query = ''trace_id:="''$''${__trace.traceId}" AND span_id:="''$''${__span.spanId}"'';
                  };
                }
              ];
            };
            dashboards.settings.providers = [
              {
                disableDeletion = true;
                options.path = dashboards;
              }
            ];
          };
        };

        # --- [SYSTEMD]

        systemd.services = {
          victorialogs = {
            after = [ "victoriametrics.service" ];
            wants = [ "victoriametrics.service" ];
          };
          victoriatraces = {
            after = [ "victoriametrics.service" ];
            wants = [ "victoriametrics.service" ];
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
          };
          grafana = {
            after = map (name: "${name}.service") victoriaServices;
            wants = map (name: "${name}.service") victoriaServices;
            serviceConfig.ExecStartPre = lib.mkBefore [ (lib.getExe ensureGrafanaKey) ];
          };
        };
      };

    # --- [DARWIN]

    darwin.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host site;
        inherit (site.network.tailnet) magicDnsSuffix;
        collectorConfig = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (mkHostAgent {
          inherit host;
          platform = pkgs.stdenv.hostPlatform;
          metricsEndpoint = "https://victoriametrics.${magicDnsSuffix}${otlpPaths.metrics}";
        });
      in
      {
        imports = [ siteOptions ];

        # --- [LAUNCHD]

        config.launchd.daemons.otelcol = lib.mkIf (magicDnsSuffix != null) {
          command = "${lib.getExe pkgs.local.opentelemetry-collector-contrib} --config=file:${collectorConfig}";
          serviceConfig = {
            KeepAlive = true;
            RunAtLoad = true;
            StandardOutPath = "/var/log/otelcol.log";
            StandardErrorPath = "/var/log/otelcol.log";
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host site;
        inherit (site.network.tailnet) magicDnsSuffix;
        resourceAttributes =
          hostAttributes host pkgs.stdenv.hostPlatform
          |> lib.mapAttrsToList (key: value: "${key}=${value}")
          |> lib.concatStringsSep ",";
      in
      {
        imports = [ siteOptions ];

        # --- [SESSION_VARIABLES]

        home.sessionVariables = lib.mkIf (magicDnsSuffix != null) {
          OTEL_EXPORTER_OTLP_METRICS_ENDPOINT = "https://victoriametrics.${magicDnsSuffix}${otlpPaths.metrics}";
          OTEL_EXPORTER_OTLP_LOGS_ENDPOINT = "https://victorialogs.${magicDnsSuffix}${otlpPaths.logs}";
          OTEL_EXPORTER_OTLP_TRACES_ENDPOINT = "https://victoriatraces.${magicDnsSuffix}${otlpPaths.traces}";
          OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
          OTEL_RESOURCE_ATTRIBUTES = resourceAttributes;
        };
      };
  };
}
