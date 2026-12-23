{
  aspects,
  config,
  lib,
  self,
  webPorts,
  ...
}:
let
  inherit (config.local) theme;
  loopback = "127.0.0.1";

  # --- [SIGNALS] ------------------------------------------------------------------------

  signals = {
    metrics = {
      service = "victoriametrics";
      plugin = "victoriametrics-metrics-datasource";
      port = 8428;
      path = "/opentelemetry/v1/metrics";
    };
    logs = {
      service = "victorialogs";
      plugin = "victoriametrics-logs-datasource";
      port = 9428;
      path = "/insert/opentelemetry/v1/logs";
    };
    traces = {
      service = "victoriatraces";
      plugin = "jaeger";
      port = 10428;
      path = "/insert/opentelemetry/v1/traces";
    };
  };
  stores = lib.catAttrs "service" (lib.attrValues signals);
  datasource = signal: {
    uid = signals.${signal}.service;
    type = signals.${signal}.plugin;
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

  # --- [CLIENT_ENVIRONMENT] -------------------------------------------------------------

  hostAttributes =
    host:
    let
      platform = lib.systems.elaborate host.system;
    in
    {
      "host.name" = host.name;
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
      revision =
        context: ''set(${context}.attributes["host.configuration.revision"], "${self.lib.revision}")'';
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
      processors = {
        resource.attributes = lib.mapAttrsToList (key: value: {
          inherit key value;
          action = "upsert";
        }) attributes;
        transform = {
          metric_statements = [
            ''${revision "datapoint"} where metric.name == "system.uptime"''
          ];
          log_statements = [ (revision "resource") ];
        };
      };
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
          processors = [
            "resource"
            "transform"
          ];
          exporters = [ "otlp_http/${signal}" ];
        }) ({ metrics = "host_metrics"; } // onLinux { logs = "journald"; });
      };
    };

  # --- [STORE_DASHBOARDS] ---------------------------------------------------------------

  storeDashboard = ''
    (.. | strings) |= (
        gsub("version=~\"victoria-[a-z]+-[.][*]\""; "job=\"\($job)\"")
        | gsub("short_version"; "version")
        | gsub("min_over_time[(]up[{]"; "present_over_time(vm_app_version{")
    )
    | (.templating.list[] | select(.name == "version")) |= {
        name, label, type: "custom", $version, query: $version, current: {text: $version, value: $version}
    }
    | del(.. | objects | .targets[]? | select(.expr | test("vt_(max_disk_space_usage_bytes|too_long_lines_skipped_total)")))
  '';

  # --- [FLEET_DASHBOARDS] ---------------------------------------------------------------

  kinds =
    let
      legend = {
        displayMode = "list";
        placement = "bottom";
        showLegend = true;
      };
      tooltip = {
        mode = "multi";
        sort = "desc";
      };
    in
    {
      lines = {
        type = "timeseries";
        options = { inherit legend tooltip; };
        fieldConfig.defaults.custom.lineWidth = 2;
        target.range = true;
      };
      bars = lib.recursiveUpdate kinds.lines {
        interval = "15m";
        fieldConfig.defaults.custom = {
          drawStyle = "bars";
          fillOpacity = 80;
          lineWidth = 0;
          stacking.mode = "normal";
        };
      };
      ranks = {
        type = "bargauge";
        options = {
          displayMode = "basic";
          orientation = "horizontal";
          reduceOptions.calcs = [ "lastNotNull" ];
        };
        fieldConfig.defaults.color = {
          mode = "fixed";
          fixedColor = "blue";
        };
        target.instant = true;
      };
      table = {
        type = "table";
        target = {
          instant = true;
          format = "table";
        };
        transformations = [
          {
            id = "labelsToFields";
            options.mode = "columns";
          }
          { id = "merge"; }
          {
            id = "organize";
            options = {
              excludeByName.Time = true;
              indexByName = {
                "host.name" = 0;
                "host.configuration.revision" = 1;
                Value = 2;
              };
              renameByName = {
                "host.name" = "Host";
                "host.configuration.revision" = "Revision";
                Value = "Uptime";
              };
            };
          }
        ];
      };
      records = {
        type = "logs";
        options = {
          enableLogDetails = true;
          showTime = true;
          sortOrder = "Descending";
          wrapLogMessage = true;
        };
        target.queryType = "instant";
      };
      counts = lib.recursiveUpdate kinds.bars { target.queryType = "statsRange"; };
    };
  dashboard =
    folder:
    { title, panels }:
    {
      inherit title;
      uid = "fleet-${lib.toLower folder}";
      tags = [ "fleet" ];
      schemaVersion = 42;
      graphTooltip = 1;
      refresh = "1m";
      time = {
        from = "now-24h";
        to = "now";
      };
      panels = lib.imap0 (
        index:
        {
          title,
          expr,
          kind ? "lines",
          unit ? "short",
          legend ? "",
          description ? "",
        }:
        let
          shape = kinds.${kind};
        in
        removeAttrs shape [ "target" ]
        // {
          inherit title description;
          id = index + 1;
          datasource = datasource (if shape.target ? queryType then "logs" else "metrics");
          gridPos = {
            h = 9;
            w = 12;
            x = 12 * lib.mod index 2;
            y = 9 * (index / 2);
          };
          fieldConfig = lib.recursiveUpdate {
            defaults = {
              inherit unit;
              color.mode = "palette-classic";
              min = 0;
            };
            overrides =
              lib.mapAttrsToList
                (fixedColor: outcomes: {
                  matcher = {
                    id = "byRegexp";
                    options = "/^(${outcomes})$/";
                  };
                  properties = [
                    {
                      id = "color";
                      value = {
                        inherit fixedColor;
                        mode = "fixed";
                      };
                    }
                  ];
                })
                {
                  green = "success|completed";
                  red = "failure|failed";
                  gray = "stopped|interrupted";
                };
          } shape.fieldConfig or { };
          targets = [
            (
              shape.target
              // {
                inherit expr;
                refId = "A";
                legendFormat = legend;
              }
            )
          ];
        }
      ) panels;
    };
  views = {
    Build = {
      title = "Nx and caches";
      panels = [
        {
          title = "Tasks by outcome";
          kind = "bars";
          legend = "{{nx.task.outcome}}";
          expr = ''sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))'';
        }
        {
          title = "Cache hits among successful cacheable tasks";
          description = "Share over the preceding hour.";
          unit = "percentunit";
          legend = "{{host.name}}";
          expr = ''
            sum by ("host.name") (sum_over_time({"nx.tasks","nx.task.outcome"=~"local.*|remote.*"}[1h]) or 0 * sum_over_time({"nx.tasks","nx.task.outcome"="miss"}[1h]))
              / sum by ("host.name") (sum_over_time({"nx.tasks","nx.task.outcome"=~"local.*|remote.*|miss"}[1h]))
          '';
        }
        {
          title = "Run time by outcome";
          kind = "bars";
          unit = "s";
          legend = "{{nx.run.outcome}}";
          expr = ''sum by ("nx.run.outcome") (sum_over_time({"nx.run.duration_sum"}[$__interval]))'';
        }
        {
          title = "Task time by target";
          description = "Tasks that overlap or share a batch each count their full duration.";
          kind = "ranks";
          unit = "s";
          legend = "{{nx.task.target}}";
          expr = ''topk(10, sum by ("nx.task.target") (sum_over_time({"nx.task.duration_sum","nx.task.outcome"!~"local.*|remote.*"}[$__range])))'';
        }
        {
          title = "Failed tasks";
          kind = "ranks";
          legend = "{{nx.task.project}}:{{nx.task.target}}";
          expr = ''topk(10, sum by ("nx.task.project","nx.task.target") (sum_over_time({"nx.tasks","nx.task.outcome"="failure"}[$__range])))'';
        }
        {
          title = "Nx cache requests";
          kind = "bars";
          legend = "{{cache.operation}} {{cache.outcome}}";
          expr = ''sum by ("cache.operation","cache.outcome") (increase({"cache.requests"}[$__interval]))'';
        }
        {
          title = "Nx cache bytes restored and stored";
          description = "The server transmits restored bytes and receives stored ones.";
          kind = "bars";
          unit = "bytes";
          legend = "{{network.io.direction}}";
          expr = ''sum by ("network.io.direction") (increase({"cache.io"}[$__interval]))'';
        }
        {
          title = "Nx cache response time, 95th percentile";
          unit = "s";
          legend = "{{http.request.method}} {{cache.outcome}}";
          expr = ''histogram_quantile(0.95, sum by (le,"http.request.method","cache.outcome") (increase({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h])))'';
        }
        {
          title = "Nx cache disk in use";
          unit = "percentunit";
          legend = "{{host.name}}";
          expr = ''max by ("host.name") ({"cache.disk.usage"}) / max by ("host.name") ({"cache.disk.limit"})'';
        }
        {
          title = "Nx uploads waiting for object storage";
          legend = "{{host.name}}";
          expr = ''max by ("host.name") ({"cache.upload.queue.depth"})'';
        }
      ];
    };
    Infrastructure = {
      title = "Hosts";
      panels = [
        {
          title = "Uptime and running revision";
          kind = "table";
          unit = "s";
          expr = ''max by ("host.name","host.configuration.revision") ({"system.uptime"})'';
        }
        {
          title = "Out-of-memory kills";
          kind = "counts";
          legend = "{{host.name}}";
          expr = ''syslog.identifier:=kernel "Out of memory: Killed process" | stats by (host.name) count() kills'';
        }
        {
          title = "CPU in use";
          unit = "percentunit";
          legend = "{{host.name}}";
          expr = ''sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"}))'';
        }
        {
          title = "Load per logical CPU";
          legend = "{{host.name}}";
          expr = ''max by ("host.name") ({"system.cpu.load_average.1m"}) / max by ("host.name") ({"system.cpu.logical.count"})'';
        }
        {
          title = "Memory in use";
          unit = "percentunit";
          legend = "{{host.name}}";
          expr = ''max by ("host.name") ({"system.memory.usage",state="used"}) / sum by ("host.name") (max by ("host.name",state) ({"system.memory.usage"}))'';
        }
        {
          title = "Swap in use";
          unit = "bytes";
          legend = "{{host.name}}";
          expr = ''sum by ("host.name") ({"system.paging.usage",state="used"})'';
        }
        {
          title = "Free disk space";
          unit = "bytes";
          legend = "{{host.name}} {{mountpoint}}";
          expr = ''max by ("host.name",mountpoint) ({"system.filesystem.usage",state="free",mountpoint=~"/|/home"})'';
        }
        {
          title = "Time the busiest disk spends on I/O";
          description = "macOS adds up concurrent requests, so a Mac can pass 100%.";
          unit = "percentunit";
          legend = "{{host.name}}";
          expr = ''max by ("host.name") (rate({"system.disk.io_time"}))'';
        }
        {
          title = "Busiest disk throughput";
          unit = "Bps";
          legend = "{{host.name}} {{direction}}";
          expr = ''max by ("host.name",direction) (rate({"system.disk.io"}))'';
        }
        {
          title = "Busiest network interface";
          unit = "Bps";
          legend = "{{host.name}} {{direction}}";
          expr = ''max by ("host.name",direction) (rate({"system.network.io",device!~"lo.*"}))'';
        }
        {
          title = "Nix cache uploads";
          description = "An unretained path names a derivation the hook could not root. Its outputs still upload.";
          kind = "counts";
          legend = "{{host.name}} {{__name__}}";
          expr = ''journald._SYSTEMD_UNIT:="niks3-auto-upload.service" | stats by (host.name) count() if ("Upload complete") batches, count() if ("cannot retain it") unretained'';
        }
        {
          title = "Failed units";
          kind = "records";
          expr = ''syslog.identifier:=systemd "Failed with result" | fields _time, _msg, severity_text, host.name'';
        }
      ];
    };
    Services = {
      title = "Agents and telemetry";
      panels = [
        {
          title = "Time since each sender's last sample";
          kind = "ranks";
          unit = "s";
          legend = "{{service.name}} on {{host.name}}";
          expr = ''sort_desc(time() - max by ("service.name","host.name") (tlast_over_time({__name__=~"otelcol_process_uptime|cache.disk.entries|t3_server_resident_bytes|process.uptime"}[$__range])))'';
        }
        {
          title = "Metric points collectors failed to send";
          kind = "bars";
          legend = "{{host.name}}";
          expr = ''sum by ("host.name") (increase(otelcol_exporter_send_failed_metric_points[$__interval]))'';
        }
        {
          title = "T3 export failures";
          kind = "bars";
          legend = "{{host.name}} {{signal}} {{reason}}";
          expr = ''sum by ("host.name",signal,reason) (increase(t3_otlp_export_attempt_failures_total[$__interval]))'';
        }
        {
          title = "Agent runs by outcome";
          kind = "bars";
          legend = "{{outcome}}";
          expr = "sum by (outcome) (increase(t3_runs_total[$__interval]))";
        }
        {
          title = "Agent runs that failed or were interrupted";
          kind = "bars";
          legend = "{{provider}} {{outcome}}";
          expr = ''sum by (provider,outcome) (increase(t3_runs_total{outcome!="completed"}[$__interval]))'';
        }
        {
          title = "Provider sessions opened and released";
          kind = "bars";
          legend = "{{operation}} {{outcome}}";
          expr = "sum by (operation,outcome) (increase(t3_provider_sessions_total[$__interval]))";
        }
        {
          title = "Wait before a run starts, 95th percentile";
          unit = "ms";
          legend = "{{provider}}";
          expr = "histogram_quantile(0.95, sum by (provider,le) (increase(t3_run_queue_wait_bucket[1h])))";
        }
        {
          title = "Agent process memory";
          unit = "bytes";
          legend = "{{host.name}} {{group}}";
          expr = ''max by ("host.name",group) (t3_process_group_resident_bytes)'';
        }
        {
          title = "Agent process CPU";
          unit = "percent";
          legend = "{{host.name}} {{group}}";
          expr = ''max by ("host.name",group) (t3_process_group_cpu_percent)'';
        }
        {
          title = "Failed MCP calls";
          kind = "bars";
          legend = "{{service.name}} {{error.type}}";
          expr = ''sum by ("service.name","error.type") (increase({"mcp.server.operation.duration_count","error.type"!=""}[$__interval]))'';
        }
        {
          title = "Warnings and errors with a trace";
          kind = "records";
          expr = ''severity_text:~"(?i)^(warn|error|fatal)" trace_id:* | fields _time, _msg, severity_text, host.name, service.name, trace_id, span_id'';
        }
      ];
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
        dashboards = pkgs.runCommandLocal "grafana-dashboards" { nativeBuildInputs = [ pkgs.jq ]; } ''
          mkdir -p "$out"/{${lib.concatStringsSep "," (lib.attrNames views)}}
          ${lib.concatMapStringsSep "\n" (name: ''
            jq --arg job ${name} --arg version ${config.services.${name}.package.version} \
              -f ${pkgs.writeText "store-dashboard.jq" storeDashboard} \
              ${config.services.${name}.package.src}/dashboards/vm/${name}.json >"$out/Services/${name}.json"
          '') stores}
          ${lib.concatMapAttrsStringSep "\n" (folder: view: ''
            cp ${
              (pkgs.formats.json { }).generate "${folder}.json" (dashboard folder view)
            } "$out/${folder}/fleet.json"
          '') views}
        '';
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
        imports = [ aspects.nixos.telemetry-agent ];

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

            tailscale.serve = {
              enable = true;
              services = lib.genAttrs ([ "grafana" ] ++ stores) (name: {
                endpoints."tcp:${toString webPorts.websecure}" = "tls-terminated-tcp://${socket name}";
              });
            };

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
                      inherit (datasource "metrics") uid type;
                      name = "VictoriaMetrics";
                      url = urls.victoriametrics;
                      isDefault = true;
                      jsonData.exemplarTraceIdDestinations = [
                        {
                          name = "trace_id";
                          datasourceUid = (datasource "traces").uid;
                        }
                      ];
                    }
                    {
                      inherit (datasource "logs") uid type;
                      name = "VictoriaLogs";
                      url = urls.victorialogs;
                      jsonData.otelPreset = {
                        enabled = true;
                        tracesDatasourceUid = (datasource "traces").uid;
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
                      inherit (datasource "traces") uid type;
                      name = "VictoriaTraces";
                      url = "${urls.victoriatraces}/select/jaeger";
                      jsonData.tracesToLogsV2 = {
                        datasourceUid = (datasource "logs").uid;
                        customQuery = true;
                        query = ''trace_id:="''$''${__trace.traceId}" AND span_id:="''$''${__span.spanId}"'';
                      };
                    }
                  ];
                };
                dashboards.settings.providers = [
                  {
                    disableDeletion = true;
                    options = {
                      path = dashboards;
                      foldersFromFilesStructure = true;
                    };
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
        home.sessionVariables = telemetry osConfig.local // {
          OTEL_METRICS_EXPORTER = "otlp";
        };
      };
  };
}
