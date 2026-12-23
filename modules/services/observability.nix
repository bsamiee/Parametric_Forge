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

  # --- [SIGNALS] ------------------------------------------------------------------------

  signals = {
    metrics = {
      service = "victoriametrics";
      port = 8428;
      path = "/opentelemetry/v1/metrics";
    };
    logs = {
      service = "victorialogs";
      port = 9428;
      path = "/insert/opentelemetry/v1/logs";
    };
    traces = {
      service = "victoriatraces";
      port = 10428;
      path = "/insert/opentelemetry/v1/traces";
    };
  };
  stores = lib.catAttrs "service" (lib.attrValues signals);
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

  # --- [CLIENT_ENVIRONMENT] -------------------------------------------------------------

  hostAttributes =
    host:
    let
      platform = lib.systems.elaborate host.system;
    in
    {
      "host.name" = host.name;
      "host.configuration.revision" = self.lib.revision;
      "os.type" = platform.parsed.kernel.name;
      "host.arch" = platform.go.GOARCH;
    };
  telemetry =
    local:
    let
      urls = origins local;
    in
    lib.mapAttrs' (
      signal: store:
      lib.nameValuePair "OTEL_EXPORTER_OTLP_${lib.toUpper signal}_ENDPOINT" "${urls.${store.service}}${store.path}"
    ) signals
    // {
      OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
      OTEL_METRICS_EXPORTER = "otlp";
      OTEL_RESOURCE_ATTRIBUTES =
        hostAttributes local.host
        |> lib.mapAttrsToList (key: value: "${key}=${value}")
        |> lib.concatStringsSep ",";
    };

  # --- [HOST_COLLECTOR] -----------------------------------------------------------------

  hostCollector =
    local:
    let
      attributes = hostAttributes local.host;
      endpoints = telemetry local;
      metrics = endpoints.OTEL_EXPORTER_OTLP_METRICS_ENDPOINT;
      onLinux = lib.optionalAttrs (local.host.class == "nixos");
    in
    {
      receivers = {
        host_metrics.scrapers =
          lib.genAttrs [
            "cpu"
            "disk"
            "filesystem"
            "load"
            "memory"
            "network"
            "paging"
            "processes"
            "system"
          ] (_: { })
          // onLinux { memory.metrics."system.linux.memory.available".enabled = true; }
          // lib.optionalAttrs (local.host.modality == "bare-metal") { hardware = { }; };
      }
      // onLinux { journald.convert_to_semantic_conventions = true; };
      processors.resource.attributes = lib.mapAttrsToList (key: value: {
        inherit key value;
        action = "upsert";
      }) attributes;
      exporters = {
        "otlp_http/metrics".metrics_endpoint = metrics;
      }
      // onLinux {
        "otlp_http/logs" = {
          logs_endpoint = endpoints.OTEL_EXPORTER_OTLP_LOGS_ENDPOINT;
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
                endpoint = metrics;
              };
            }
          ];
        };
        pipelines = lib.mapAttrs (signal: receiver: {
          receivers = [ receiver ];
          processors = [ "resource" ];
          exporters = [ "otlp_http/${signal}" ];
        }) ({ metrics = "host_metrics"; } // onLinux { logs = "journald"; });
      };
    };
in
{

  _module.args = { inherit telemetry; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.telemetry-agent =
      { config, pkgs, ... }:
      {
        imports = [ siteOptions ];
        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = hostCollector config.local;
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
        inherit (config.local.site.network.tailnet) services;
        urls = origins config.local;
        socket =
          name:
          let
            listener = lib.head listeners.${name};
          in
          "${listener.address}:${toString listener.port}";
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        dashboards = pkgs.runCommandLocal "grafana-dashboards" { } (
          lib.concatMapStringsSep "\n" (
            name:
            ''install -Dm644 ${
              config.services.${name}.package.src
            }/dashboards/vm/${name}.json "$out/${name}.json"''
          ) stores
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

        # --- [PORTS]

        local.listeners =
          lib.mapAttrs' (_: store: lib.nameValuePair store.service [ { inherit (store) port; } ]) signals
          // {
            grafana = [
              {
                port = config.services.grafana.settings.server.http_port;
                address = config.services.grafana.settings.server.http_addr;
              }
            ];
          };

        # --- [SERVICES]

        services =
          lib.genAttrs stores (name: {
            enable = true;
            listenAddress = socket name;
            extraOptions = [
              "-pushmetrics.url=${urls.victoriametrics}/api/v1/import/prometheus"
              ''-pushmetrics.extraLabel=job="${name}",instance="${host.name}"''
            ];
          })
          // {

            # --- [TAILSCALE]

            tailscale.serve.services = lib.genAttrs ([ "grafana" ] ++ stores) (name: {
              endpoints = lib.mapAttrs' (
                _: endpoint:
                lib.nameValuePair "${endpoint.transport}:${toString endpoint.port}" "${endpoint.proxy}://${socket name}"
              ) services.${name}.endpoints;
            });

            # --- [GRAFANA]

            grafana = {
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
                  cookie_secure = true;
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

          };

        systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkBefore [
          (lib.getExe ensureGrafanaKey)
        ];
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
        log = "/var/log/otelcol.log";
        settings = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (hostCollector config.local);
      in
      {
        imports = [ siteOptions ];

        # --- [LAUNCHD]

        launchd.daemons.otelcol = {
          command = "${lib.getExe pkgs.local.opentelemetry-collector-contrib} --config=file:${settings}";
          serviceConfig = {
            KeepAlive = true;
            StandardOutPath = log;
            StandardErrorPath = log;
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      { osConfig, ... }:
      {
        home.sessionVariables = telemetry osConfig.local;
      };
  };
}
