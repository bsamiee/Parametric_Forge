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
  socket =
    local: name:
    let
      listener = lib.head local.listeners.${name};
    in
    "${listener.address}:${toString listener.port}";
  origins =
    local:
    lib.mapAttrs (
      name: service: if local.listeners ? ${name} then "http://${socket local name}" else service.url
    ) local.site.network.tailnet.services;
  endpoints =
    local: lib.mapAttrs (_: store: "${(origins local).${store.service}}${store.path}") signals;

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
    lib.mapAttrs' (signal: lib.nameValuePair "OTEL_EXPORTER_OTLP_${lib.toUpper signal}_ENDPOINT") (
      endpoints local
      // lib.optionalAttrs (local.listeners ? opentelemetry-collector) {
        traces = "http://${socket local "opentelemetry-collector"}/v1/traces";
      }
    )
    // {
      OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
      OTEL_RESOURCE_ATTRIBUTES =
        hostAttributes local.host
        |> lib.mapAttrsToList (key: value: "${key}=${value}")
        |> lib.concatStringsSep ",";
    };

  # --- [HOST_COLLECTOR] -----------------------------------------------------------------

  collectorListener.opentelemetry-collector = [ { port = 14318; } ];
  hostCollector =
    local:
    let
      attributes = hostAttributes local.host;
      inherit (endpoints local) logs metrics traces;
    in
    lib.recursiveUpdate
      {
        receivers.otlp.protocols.http.endpoint = socket local "opentelemetry-collector";
        receivers.host_metrics.scrapers =
          lib.genAttrs [
            "cpu"
            "disk"
            "filesystem"
            "load"
            "memory"
            "network"
            "paging"
            "system"
          ] (_: { })
          // {
            network.metrics."system.network.connections".enabled = false;
          };
        processors = {
          filter.trace_conditions = [
            ''resource.attributes["service.name"] == "t3code-server" and span.status.code != STATUS_CODE_ERROR and Len(span.events) == 0 and span.end_time_unix_nano - span.start_time_unix_nano < 10000000 and not IsMatch(span.span_id.string, "00$")''
          ];
          resource.attributes =
            lib.mapAttrsToList (key: value: {
              inherit key value;
              action = "upsert";
            }) attributes
            ++ [
              {
                key = "signal_to_metrics.service.instance.id";
                action = "delete";
              }
            ];
          transform.metric_statements = [
            ''set(datapoint.attributes["host.configuration.revision"], "${self.lib.revision}") where metric.name == "system.uptime"''
          ];
        };
        exporters."otlp_http/metrics".metrics_endpoint = metrics;
        exporters."otlp_http/traces".traces_endpoint = traces;
        service = {
          telemetry = {
            resource.attributes = lib.attrsToList attributes;
            logs.level = "warn";
            metrics.readers = [
              {
                periodic.exporter.otlp = {
                  protocol = "http/protobuf";
                  endpoint = metrics;
                };
              }
            ];
          };
          pipelines.metrics = {
            receivers = [ "host_metrics" ];
            processors = [
              "resource"
              "transform"
            ];
            exporters = [ "otlp_http/metrics" ];
          };
          pipelines.traces = {
            receivers = [ "otlp" ];
            processors = [ "filter" ];
            exporters = [ "otlp_http/traces" ];
          };
        };
      }
      (
        lib.optionalAttrs (local.host.class == "nixos") {
          receivers = {
            host_metrics.scrapers.memory.metrics."system.linux.memory.available".enabled = true;
            journald.convert_to_semantic_conventions = true;
            file_log = {
              include = [ "/proc/pressure/{cpu,io,memory}" ];
              start_at = "beginning";
              on_truncate = "read_whole_file";
              poll_interval = "1m";
            };
          };
          connectors.signal_to_metrics.logs =
            map
              (name: {
                inherit name;
                unit = "s";
                conditions = [
                  ''Format("system.%s.linux.pressure.%s_time", [log.attributes["log.file.name"], Substring(log.body, 0, 4)]) == "${name}"''
                ];
                gauge.value = ''Double(ExtractPatterns(log.body, "total=(?P<total>[0-9]+)")["total"]) / 1000000.0'';
              })
              [
                "system.cpu.linux.pressure.some_time"
                "system.io.linux.pressure.full_time"
                "system.io.linux.pressure.some_time"
                "system.memory.linux.pressure.full_time"
                "system.memory.linux.pressure.some_time"
              ];
          exporters."otlp_http/logs" = {
            logs_endpoint = logs;
            headers."VL-Stream-Fields" = "service.name,host.name,journald._SYSTEMD_UNIT";
          };
          service.pipelines = {
            metrics.receivers = [
              "host_metrics"
              "signal_to_metrics"
            ];
            logs = {
              receivers = [ "journald" ];
              processors = [ "resource" ];
              exporters = [ "otlp_http/logs" ];
            };
            "logs/pressure" = {
              receivers = [ "file_log" ];
              exporters = [ "signal_to_metrics" ];
            };
          };
        }
      );

  # --- [FLEET_DASHBOARDS] ---------------------------------------------------------------

  panel =
    signal: query: shape: title: unit: legendFormat: expr:
    lib.recursiveUpdate shape {
      inherit title;
      datasource = datasource signal;
      targets = [
        (
          query
          // {
            inherit expr legendFormat;
            refId = "A";
          }
        )
      ];
      fieldConfig = {
        defaults = {
          inherit unit;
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
              red = "failure|failed|.* ERROR";
              gray = "stopped|interrupted";
              blue = "local_hit";
              dark-blue = "remote_hit";
              super-light-blue = "local_kept";
              orange = "miss";
              purple = "uncacheable";
            };
      };
    };
  shapes = {
    lines = {
      type = "timeseries";
      options.tooltip.mode = "multi";
      fieldConfig.defaults.custom.lineWidth = 2;
    };
    bars = lib.recursiveUpdate shapes.lines {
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
      };
      fieldConfig.defaults.color = {
        mode = "fixed";
        fixedColor = "blue";
      };
    };
    records = {
      type = "logs";
      options = {
        enableLogDetails = true;
        showTime = true;
      };
    };
  };
  lines = panel "metrics" { } shapes.lines;
  bars = panel "metrics" { } shapes.bars;
  ranks = panel "metrics" { instant = true; } shapes.ranks;
  logBars = panel "logs" { queryType = "statsRange"; } shapes.bars;
  logRanks = panel "logs" { queryType = "stats"; } shapes.ranks;
  records = title: panel "logs" { queryType = "instant"; } shapes.records title "short" "";
  dashboard =
    folder:
    { title, panels }:
    {
      inherit title;
      uid = "fleet-${lib.toLower folder}";
      schemaVersion = 42;
      graphTooltip = 1;
      refresh = "1m";
      time = {
        from = "now-24h";
        to = "now";
      };
      panels = lib.imap0 (
        index: view:
        view
        // {
          id = index + 1;
          gridPos = {
            h = 9;
            w = 12;
            x = 12 * lib.mod index 2;
            y = 9 * (index / 2);
          };
        }
      ) panels;
    };
  views = {
    Build = {
      title = "Nx and caches";
      panels = [
        (bars "Tasks by outcome" "short" "{{nx.task.outcome}}" ''
          sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))
        '')
        (lines "Cache hits among successful cacheable tasks, by hour" "percentunit" "{{host.name}}" ''
          WITH (tasks = sum_over_time({"nx.tasks","nx.task.outcome"=~"local.*|remote.*|miss"}[1h]))
          sum by ("host.name") (label_mismatch(tasks, "nx.task.outcome", "miss") or 0 * tasks) / sum by ("host.name") (tasks)
        '')
        (logRanks "Tasks run again at a hash that ran before" "short" "{{nx.task.id}}" ''
          _msg:="nx.task" nx.task.outcome:in(miss,failure) | stats by (nx.task.id,nx.task.hash) count() runs | math runs - 1 as repeats
            | filter repeats:>0 | stats by (nx.task.id) sum(repeats) repeats | sort by (repeats desc) | limit 10
        '')
        (ranks "Task time by target, overlaps counted in full" "s" "{{nx.task.target}}" ''
          topk(10, sum by ("nx.task.target") (sum_over_time({"nx.task.duration_sum","nx.task.outcome"!~"local.*|remote.*"}[$__range])))
        '')
        (bars "Run time by outcome" "s" "{{nx.run.outcome}}" ''
          sum by ("nx.run.outcome") (sum_over_time({"nx.run.duration_sum"}[$__interval]))
        '')
        (ranks "Failed tasks" "short" "{{nx.task.project}}:{{nx.task.target}}" ''
          topk(10, sum by ("nx.task.project","nx.task.target") (sum_over_time({"nx.tasks","nx.task.outcome"="failure"}[$__range])))
        '')
        (bars "Nx cache requests" "short" "{{cache.operation}} {{cache.outcome}}" ''
          sum by ("cache.operation","cache.outcome") (increase({"cache.requests"}[$__interval]))
        '')
        (bars "Nx cache bytes restored (transmit) and stored (receive)" "bytes" "{{network.io.direction}}"
          ''
            sum by ("network.io.direction") (increase({"cache.io"}[$__interval]))
          ''
        )
        (lines "Nx cache response time, 95th percentile" "s" "{{http.request.method}} {{cache.outcome}}" ''
          histogram_quantile(0.95, sum by (le,"http.request.method","cache.outcome") (increase({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h])))
        '')
        (lines "Nx cache disk in use" "percentunit" "{{host.name}}" ''
          max by ("host.name") ({"cache.disk.usage"}) / max by ("host.name") ({"cache.disk.limit"})
        '')
        (lines "Nx uploads waiting for object storage" "short" "{{host.name}}" ''
          max by ("host.name") ({"cache.upload.queue.depth"})
        '')
      ];
    };
    Infrastructure = {
      title = "Hosts";
      panels = [
        (ranks "Uptime and running revision" "s" "{{host.name}} {{host.configuration.revision}}" ''
          max by ("host.name","host.configuration.revision") ({"system.uptime"})
        '')
        (logBars "Processes the kernel or systemd-oomd killed for memory" "short"
          "{{host.name}} {{syslog.identifier}}"
          ''
            syslog.identifier:in(kernel,systemd-oomd) ("Killed process" or "for killing") | stats by (host.name,syslog.identifier) count() kills
          ''
        )
        (lines "CPU in use" "percentunit" "{{host.name}}" ''
          sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"}))
        '')
        (lines "Time work stalled for CPU, memory or I/O on Linux" "percentunit"
          "{{host.name}} {{resource}}"
          ''
            max by ("host.name",resource) (label_replace(rate({__name__=~"system.+pressure.some_time"}) keep_metric_names, "resource", "$1", "__name__", "system.(.+).linux.+"))
          ''
        )
        (lines "Load per logical CPU" "short" "{{host.name}}" ''
          max by ("host.name") ({"system.cpu.load_average.1m"}) / max by ("host.name") ({"system.cpu.logical.count"})
        '')
        (lines "Memory in use" "percentunit" "{{host.name}}" ''
          max by ("host.name") ({"system.memory.usage",state="used"}) / sum by ("host.name") (max by ("host.name",state) ({"system.memory.usage"}))
        '')
        (lines "Swap in use" "bytes" "{{host.name}}" ''
          sum by ("host.name") ({"system.paging.usage",state="used"})
        '')
        (lines "Free disk space" "bytes" "{{host.name}} {{mountpoint}}" ''
          max by ("host.name",mountpoint) ({"system.filesystem.usage",state="free",mountpoint=~"/|/home"})
        '')
        (lines "Busiest disk I/O time, a sum of overlapping requests on macOS" "percentunit" "{{host.name}}"
          ''
            max by ("host.name") (rate({"system.disk.io_time"}))
          ''
        )
        (lines "Busiest disk throughput" "Bps" "{{host.name}} {{direction}}" ''
          max by ("host.name",direction) (rate({"system.disk.io"}))
        '')
        (lines "Busiest network interface" "Bps" "{{host.name}} {{direction}}" ''
          max by ("host.name",direction) (rate({"system.network.io",device!~"lo.*"}))
        '')
        (logBars "Nix cache upload batches (INFO) and failures (ERROR)" "short" "{{host.name}} {{level}}" ''
          journald._SYSTEMD_UNIT:="niks3-auto-upload.service" ("Upload complete" or "level=ERROR") | extract "level=<level> " from _msg | stats by (host.name,level) count() uploads
        '')
        (records "Failed units" ''
          syslog.identifier:=systemd "Failed with result" | fields _time, _msg, severity_text, host.name
        '')
      ];
    };
    Services = {
      title = "Agents and telemetry";
      panels = [
        (ranks "Time since each sender's last sample" "s" "{{service.name}} on {{host.name}}" ''
          sort_desc(time() - max by ("service.name","host.name") (tlast_over_time({__name__=~"otelcol_process_uptime|cache.disk.entries|t3_server_resident_bytes|process.uptime"}[$__range])))
        '')
        (bars "Metric points and log records collectors failed to send" "short" "{{host.name}}" ''
          sum by ("host.name") (increase({__name__=~"otelcol_exporter_send_failed_.+"}[$__interval]))
        '')
        (bars "T3 export failures" "short" "{{host.name}} {{signal}} {{reason}}" ''
          sum by ("host.name",signal,reason) (increase(t3_otlp_export_attempt_failures_total[$__interval]))
        '')
        (bars "Agent runs by outcome" "short" "{{outcome}}" ''
          sum by (outcome) (increase(t3_runs_total[$__interval]))
        '')
        (bars "Agent runs that failed or were interrupted" "short" "{{provider}} {{outcome}}" ''
          sum by (provider,outcome) (increase(t3_runs_total{outcome!="completed"}[$__interval]))
        '')
        (bars "Provider sessions opened and released" "short" "{{operation}} {{outcome}}" ''
          sum by (operation,outcome) (increase(t3_provider_sessions_total[$__interval]))
        '')
        (lines "Wait before a run starts, 95th percentile" "ms" "{{provider}}" ''
          histogram_quantile(0.95, sum by (provider,le) (increase(t3_run_queue_wait_bucket[1h])))
        '')
        (lines "Agent process memory" "bytes" "{{host.name}} {{group}}" ''
          max by ("host.name",group) (t3_process_group_resident_bytes)
        '')
        (lines "Agent process CPU" "percent" "{{host.name}} {{group}}" ''
          max by ("host.name",group) (t3_process_group_cpu_percent)
        '')
        (bars "Failed MCP calls" "short" "{{service.name}} {{error.type}}" ''
          sum by ("service.name","error.type") (increase({"mcp.server.operation.duration_count","error.type"!=""}[$__interval]))
        '')
        (records "Failed tasks, warnings and errors with a trace" ''
          (severity_text:~"(?i)^(warn|error|fatal)" or nx.task.outcome:=failure) trace_id:* | fields _time, _msg, severity_text, host.name, service.name, nx.task.id, trace_id, span_id
        '')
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
        local.listeners = collectorListener;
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
        inherit (config.local) host;
        inherit (config.local.site.network.tailnet) services;
        urls = origins config.local;
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        dashboards = pkgs.runCommandLocal "grafana-dashboards" { } ''
          ${lib.concatMapAttrsStringSep "\n" (folder: view: ''
            install -Dm644 ${
              (pkgs.formats.json { }).generate "fleet.json" (dashboard folder view)
            } $out/${folder}/fleet.json
          '') views}
          ${lib.concatMapStringsSep "\n" (name: ''
            sed 's/version=~\\"victoria-[a-z]*-\.\*\\"/job=\\"${name}\\"/; s/short_version/version/g; s/min_over_time(up{/present_over_time(vm_app_version{/' \
              ${config.services.${name}.package.src}/dashboards/vm/${name}.json >$out/Services/${name}.json
          '') stores}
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
            listenAddress = socket config.local name;
            extraOptions = [
              "-http.idleConnTimeout=5m"
              "-pushmetrics.interval=1m"
              "-pushmetrics.url=${urls.victoriametrics}/api/v1/import/prometheus"
              ''-pushmetrics.extraLabel=job="${name}",instance="${host.name}"''
            ];
          })
          // {

            # --- [TAILSCALE]

            tailscale.serve = {
              enable = true;
              services = lib.genAttrs ([ "grafana" ] ++ stores) (name: {
                endpoints."tcp:${toString webPorts.websecure}" = "tls-terminated-tcp://${socket config.local name}";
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
        local.listeners = collectorListener;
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
          T3CODE_OTLP_EXPORT_INTERVAL_MS = "60000";
        };
      };
  };
}
