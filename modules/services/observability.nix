{
  aspects,
  config,
  lib,
  portOptions,
  siteOptions,
  self,
  ...
}:
let
  inherit (config.local) theme;
  loopback = "127.0.0.1";
  signals = {
    metrics = {
      service = "victoriametrics";
      path = "/opentelemetry/v1/metrics";
    };
    logs = {
      service = "victorialogs";
      path = "/insert/opentelemetry/v1/logs";
    };
    traces = {
      service = "victoriatraces";
      path = "/insert/opentelemetry/v1/traces";
    };
  };
  origins =
    local:
    lib.mapAttrs (
      name: service:
      let
        socket = lib.head local.listeners.${name};
      in
      if local.listeners ? ${name} then
        "http://${socket.address}:${toString socket.port}"
      else
        service.url
    ) local.site.network.tailnet.services;
  telemetry =
    local: platform:
    let
      urls = origins local;
    in
    lib.mapAttrs' (
      signal:
      { service, path }:
      lib.nameValuePair "OTEL_EXPORTER_OTLP_${lib.toUpper signal}_ENDPOINT" "${urls.${service}}${path}"
    ) signals
    // {
      OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
      OTEL_METRICS_EXPORTER = "otlp";
      OTEL_RESOURCE_ATTRIBUTES =
        hostAttributes local.host platform
        |> lib.mapAttrsToList (key: value: "${key}=${value}")
        |> lib.concatStringsSep ",";
    };
  hostAttributes = host: platform: {
    "host.name" = host.name;
    "host.configuration.revision" = self.lib.revision;
    "os.type" = platform.parsed.kernel.name;
    "host.arch" = platform.go.GOARCH;
  };
  hostMetricsScrapers =
    host: platform:
    lib.genAttrs [
      "cpu"
      "disk"
      "filesystem"
      "load"
      "network"
      "paging"
      "processes"
      "system"
    ] (_: { })
    // {
      memory = lib.optionalAttrs platform.isLinux {
        metrics."system.linux.memory.available".enabled = true;
      };
    }
    // lib.optionalAttrs (platform.isLinux && host.modality == "bare-metal") { hardware = { }; };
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
        host_metrics.scrapers = hostMetricsScrapers host platform;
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

  _module.args = { inherit telemetry; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.telemetry-agent =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        destinations = telemetry config.local pkgs.stdenv.hostPlatform;
      in
      {
        imports = [ siteOptions ];

        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = mkHostAgent {
            inherit (config.local) host;
            platform = pkgs.stdenv.hostPlatform;
            metricsEndpoint = destinations.OTEL_EXPORTER_OTLP_METRICS_ENDPOINT;
            logsEndpoint = destinations.OTEL_EXPORTER_OTLP_LOGS_ENDPOINT;
            journalctlPath = lib.getExe' config.systemd.package "journalctl";
          };
        };
      };

    nixos.observability =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host listeners;
        inherit (config.local.site.network.tailnet) magicDnsSuffix services;
        urls = origins config.local;
        socket =
          name:
          let
            listener = lib.head listeners.${name};
          in
          "${listener.address}:${toString listener.port}";
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        victoriaServices = lib.catAttrs "service" (lib.attrValues signals);
        pushMetrics = job: [
          "-pushmetrics.url=${urls.victoriametrics}/api/v1/import/prometheus"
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
          aspects.nixos.telemetry-agent
          portOptions
          siteOptions
        ];

        # --- [PORTS_AND_SERVICES]

        local.listeners = {
          grafana = [
            {
              port = config.services.grafana.settings.server.http_port;
              address = config.services.grafana.settings.server.http_addr;
            }
          ];
          victoriametrics = [ { port = 8428; } ];
          victorialogs = [ { port = 9428; } ];
          victoriatraces = [ { port = 10428; } ];
        };
        services.tailscale.serve.services = lib.genAttrs ([ "grafana" ] ++ victoriaServices) (name: {
          endpoints = lib.mapAttrs' (
            _: endpoint:
            lib.nameValuePair "${endpoint.transport}:${toString endpoint.port}" "${endpoint.proxy}://${socket name}"
          ) config.local.site.network.tailnet.services.${name}.endpoints;
        });

        # --- [VICTORIAMETRICS]

        services.victoriametrics = {
          enable = true;
          listenAddress = socket "victoriametrics";
          extraOptions = pushMetrics "victoriametrics";
        };

        # --- [VICTORIALOGS]

        services.victorialogs = {
          enable = true;
          listenAddress = socket "victorialogs";
          extraOptions = pushMetrics "victorialogs";
        };

        # --- [VICTORIATRACES]

        services.victoriatraces = {
          enable = true;
          listenAddress = socket "victoriatraces";
          extraOptions = pushMetrics "victoriatraces";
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
              http_addr = loopback;
            }
            // lib.optionalAttrs (magicDnsSuffix != null) {
              domain = services.grafana.host;
              root_url = "${services.grafana.url}/";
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
                  url = urls.victoriametrics;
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
                  url = urls.victorialogs;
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
                  url = "${urls.victoriatraces}/select/jaeger";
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
          metricsEndpoint =
            (telemetry config.local pkgs.stdenv.hostPlatform).OTEL_EXPORTER_OTLP_METRICS_ENDPOINT;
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
        osConfig,
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local.site.network.tailnet) magicDnsSuffix;
      in
      {
        imports = [ siteOptions ];

        # --- [SESSION_VARIABLES]

        home.sessionVariables = lib.mkIf (magicDnsSuffix != null) (
          telemetry osConfig.local pkgs.stdenv.hostPlatform
        );
      };
  };
}
