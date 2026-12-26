{
  config,
  lib,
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
  datasources =
    lib.mapAttrs (_: store: {
      uid = store.service;
      type = store.plugin;
    }) signals
    // {
      spans = {
        uid = "victoriatraces-spans";
        type = signals.logs.plugin;
      };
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

  telemetry = local: {
    OTEL_EXPORTER_OTLP_ENDPOINT = "http://${socket local "opentelemetry-collector"}";
    OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
  };

  # --- [HOST_COLLECTOR] -----------------------------------------------------------------

  collectorListener.opentelemetry-collector = [ { port = 14318; } ];
  ingress = "otlp";
  ignoredServices = "^(buildx|core:.*)$";
  keptMetrics = lib.concatStringsSep "|" [
    "system\\\\.(cpu|memory|linux\\\\.memory|filesystem|disk\\\\.io|network\\\\.io|paging|uptime)"
    "node_pressure_"
    "systemd\\\\.(unit\\\\.state|service\\\\.cpu\\\\.time)"
    "boat\\\\."
    "boatparty\\\\."
    "nx\\\\.tasks"
    "compiler\\\\.cache\\\\."
    "cache\\\\."
    "http\\\\.server\\\\.request\\\\.duration"
    "t3_(server_resident_bytes|otlp_export_attempt_failures_total|runs_total|run_queue_wait|process_group_cpu_percent)"
    "process\\\\.(cpu\\\\.time|memory\\\\.usage)"
    "otelcol_(process_uptime|exporter_(enqueue|send)_failed_)"
  ];
  niks3Severity = {
    parse_from = "attributes.level";
    overwrite_text = true;
    drop_field = true;
  };
  sinks = {
    logs = "otlp_http/logs";
    metrics = "otlp_http";
    traces = "otlp_http";
  };
  pipelines =
    processors:
    lib.mapAttrs (
      signal: receivers: {
        inherit receivers;
        processors =
          processors
          ++ lib.optionals (signal == "metrics") [
            "transform/metrics"
            "resource/metrics"
          ];
        exporters = [ sinks.${signal} ];
      }
    );
  hostCollector =
    local: revision:
    let
      inherit (endpoints local) logs metrics traces;
      collectorSocket = socket local "opentelemetry-collector";
      delivery = {
        retry_on_failure.max_elapsed_time = 0;
        sending_queue = {
          queue_size = lib.fromHexString "7fffffffffffffff";
          storage = "file_storage";
          batch = { };
        };
      };
    in
    {
      extensions.file_storage = rec {
        directory = "/var/lib/opentelemetry-collector";
        create_directory = true;
        compaction = {
          inherit directory;
          on_rebound = true;
        };
      };
      receivers = {
        otlp.protocols.http.endpoint = collectorSocket;
        host_metrics.scrapers =
          lib.genAttrs [
            "cpu"
            "filesystem"
            "memory"
            "paging"
            "system"
          ] (_: { })
          // {
            disk.exclude = {
              devices = [ "^(loop|sr|zram)" ];
              match_type = "regexp";
            };
            load.cpu_average = true;
            network = {
              include = {
                interfaces = [ "^(en|wl)" ];
                match_type = "regexp";
              };
              metrics."system.network.connections".enabled = false;
            };
          };
      };
      processors = {
        filter = {
          log_conditions = [ ''IsMatch(resource.attributes["service.name"], "${ignoredServices}")'' ];
          metric_conditions = [ ''not IsMatch(metric.name, "^(${keptMetrics})")'' ];
          trace_conditions = [
            ''IsMatch(resource.attributes["service.name"], "${ignoredServices}")''
            "span.status.code != STATUS_CODE_ERROR and Len(span.events) == 0 and span.end_time_unix_nano - span.start_time_unix_nano < 10000000"
          ];
        };
        resource.attributes = [
          {
            key = "host.name";
            value = local.host.name;
            action = "upsert";
          }
          {
            key = "host.image.version";
            value = revision;
            action = "upsert";
          }
        ];
        "transform/metrics".metric_statements = [
          ''set(datapoint.attributes["host.image.version"], resource.attributes["host.image.version"]) where metric.name == "system.uptime" and resource.attributes["host.image.version"] != nil''
        ];
        "resource/metrics".attributes =
          map
            (key: {
              inherit key;
              action = "delete";
            })
            [
              "host.image.version"
              "service.instance.id"
              "process.pid"
              "process.creation.time"
              "host.id"
              "host.arch"
              "os.type"
              "process.runtime.description"
              "process.runtime.name"
              "process.runtime.version"
            ];
      };
      exporters = {
        "otlp_http/logs" = delivery // {
          logs_endpoint = logs;
          headers."VL-Stream-Fields" = "service.name,host.name";
        };
        otlp_http = delivery // {
          metrics_endpoint = metrics;
          traces_endpoint = traces;
        };
      };
      service = {
        extensions = [ "file_storage" ];
        telemetry = {
          resource.attributes = [
            {
              name = "host.name";
              value = local.host.name;
            }
          ];
          logs.level = "warn";
          metrics = {
            level = "basic";
            readers = [
              {
                periodic.exporter.otlp = {
                  protocol = "http/protobuf";
                  endpoint = "http://${collectorSocket}/v1/metrics";
                };
              }
            ];
          };
        };
        pipelines =
          pipelines
            [
              "filter"
              "resource"
            ]
            {
              logs = [ "otlp" ];
              metrics = [
                "host_metrics"
                "otlp"
              ];
              traces = [ "otlp" ];
            };
      };
    };

  # --- [LINUX_COLLECTOR] ----------------------------------------------------------------

  linuxCollector = local: {
    receivers = {
      host_metrics.scrapers.memory.metrics."system.linux.memory.available".enabled = true;
      systemd.metrics."systemd.service.cpu.time".enabled = true;
      prometheus.config.scrape_configs = [
        {
          job_name = "pressure";
          scrape_interval = "30s";
          static_configs = [ { targets = [ (socket local "node-exporter") ]; } ];
        }
      ];
      journald = {
        convert_to_semantic_conventions = true;
        storage = "file_storage";
        matches =
          map (level: { PRIORITY = toString level; }) (lib.range 0 4)
          ++ map (unit: { _SYSTEMD_UNIT = unit; }) [
            "niks3-auto-upload.service"
            "systemd-oomd.service"
          ];
        operators = [
          {
            type = "add";
            field = ''resource["service.name"]'';
            value = ''EXPR(trimSuffix(attributes["journald.USER_UNIT"] ?? attributes["journald.UNIT"] ?? attributes["journald._SYSTEMD_USER_UNIT"] ?? attributes["journald._SYSTEMD_UNIT"] ?? attributes["syslog.identifier"], ".service"))'';
          }
          {
            type = "regex_parser";
            "if" = ''resource["service.name"] == "niks3-auto-upload"'';
            regex = "^time=\\S+ level=(?P<level>\\S+)";
            on_error = "send_quiet";
            severity = niks3Severity;
          }
        ];
      };
    };
    processors.filter.metric_conditions = [
      ''metric.name == "systemd.unit.state" and (datapoint.attributes["systemd.unit.active_state"] != "failed" or datapoint.value_int == 0)''
    ];
    service.pipelines = {
      logs.receivers = [ "journald" ];
      metrics.receivers = [
        "prometheus"
        "systemd"
      ];
    };
  };

  # --- [FLEET_DASHBOARDS] ---------------------------------------------------------------

  panel =
    signal: query: shape: title: unit: legendFormat: expr:
    lib.recursiveUpdate shape {
      inherit title;
      datasource = datasources.${signal};
      targets = [
        (
          query
          // {
            inherit expr legendFormat;
            refId = "A";
          }
        )
      ];
      fieldConfig.defaults = {
        inherit unit;
        min = 0;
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
      fieldConfig = {
        defaults = {
          color.mode = "palette-classic-by-name";
          custom = {
            drawStyle = "bars";
            fillOpacity = 80;
            lineWidth = 0;
            stacking.mode = "normal";
          };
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
              green = "success";
              red = ".*([Ff]ail(ure|ed)|unavailable).*";
              orange = ".*(rejected|retried)";
              gray = ".*(stopped|interrupted|cancelled)";
            };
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
  logRanks = panel "logs" { queryType = "stats"; } shapes.ranks;
  records = title: panel "logs" { queryType = "instant"; } shapes.records title "short" "";
  spanLines = panel "spans" { queryType = "statsRange"; } shapes.lines;
  spanRanks = panel "spans" { queryType = "stats"; } shapes.ranks;
  linked = lib.recursiveUpdate {
    fieldConfig.defaults.links = [
      {
        title = "Open trace";
        url = "/explore?schemaVersion=1&panes=${
          builtins.toJSON {
            trace = {
              datasource = datasources.traces.uid;
              queries = [
                {
                  refId = "A";
                  query = "\${__field.labels.trace_id}";
                }
              ];
            };
          }
        }";
      }
    ];
  };
  dashboard =
    folder:
    { title, sections }:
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
      panels = lib.imap1 (id: view: view // { inherit id; }) (
        lib.foldl' (
          page: section:
          let
            y = lib.foldl' lib.max 0 (map (view: view.gridPos.y + view.gridPos.h) page);
            w = 24 / lib.min 2 (lib.length section.panels);
            place =
              h: w: x: y: view:
              view
              // {
                gridPos = {
                  inherit
                    h
                    w
                    x
                    y
                    ;
                };
              };
          in
          page
          ++ [
            (place 1 24 0 y {
              type = "row";
              inherit (section) title;
            })
          ]
          ++ lib.imap0 (index: place 9 w (w * lib.mod index 2) (y + 1 + 9 * (index / 2))) section.panels
        ) [ ] sections
      );
    };
  cacheLegend = "{{cache.store}} {{cache.operation}} {{cache.outcome}}";
  undelivered = lib.concatStringsSep "|" (
    lib.mapCartesianProduct ({ step, item }: "otelcol_exporter_${step}_failed_${item}") {
      step = [
        "enqueue"
        "send"
      ];
      item = [
        "log_records"
        "metric_points"
        "spans"
      ];
    }
  );
  section = title: panels: { inherit title panels; };
  project = "boat.sandbox.label.boatparty.project";
  commandStart = ''start=~"running|waited"'';
  views = {
    Compute = {
      title = "Hosts and sandboxes";
      sections = [
        (section "Hosts" [
          (lines "CPU in use and load per logical CPU" "percentunit" "{{host.name}} {{figure}}" ''
            (label_set(sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"})), "figure", "cpu"),
              label_set(max by ("host.name") ({"system.cpu.load_average.1m"}), "figure", "load/cpu"))
          '')
          (lines "Linux CPU, memory and I/O pressure" "percentunit" "{{host.name}} {{resource}}" ''
            max by ("host.name",resource) (label_replace(rate({__name__=~"node_pressure_(cpu|io|memory)_(waiting|stalled)_seconds_total"}) keep_metric_names, "resource", "$1 $2", "__name__", "node_pressure_(.+)_(.+)_seconds_total"))
          '')
          (lines "CPU cores in use by systemd unit or process" "short" "{{host.name}} {{unit}}" ''
            topk_max(10, sum by ("host.name",unit) (label_replace(rate({"systemd.service.cpu.time"}) / 1e6, "unit", "$1", "systemd.unit.name", "(.+)[.](?:service|slice)")
              or label_replace(rate({"process.cpu.time"}), "unit", "$1", "service.name", "(.+)")))
          '')
        ])
        (section "Sandboxes" [
          (lines "Active sandboxes on the Boat account" "short" "active" ''
            max({"boat.account.sandboxes.active"})
          '')
          (lines "Mean reported sandbox CPU by project" "percentunit" "{{${project}}}" ''
            label_map(avg by ("${project}") ({"boat.sandbox.cpu.utilization"}), "${project}", "", "no project")
          '')
          (lines "Daily starts and limit at last provisioning" "short" "{{__name__}}" ''
            max by (__name__) ({__name__=~"boatparty[.]starts[.](used|limit)"})
          '')
          (lines "End-to-end sandbox run duration, median and 95th percentile" "s" "{{start}} {{figure}}" ''
            (label_set(histogram_quantile(0.5, sum by (vmrange,start) (sum_over_time({"boatparty.run.duration_bucket",${commandStart}}[1h]))), "figure", "p50"),
              label_set(histogram_quantile(0.95, sum by (vmrange,start) (sum_over_time({"boatparty.run.duration_bucket",${commandStart}}[1h]))), "figure", "p95"))
          '')
          (spanLines "Boatparty prep, wait and CPU steal (p95)" "short" "{{figure}}" ''
            "resource_attr:service.name":=boatparty name:="boatparty.run"
              | stats quantile(0.95, "span_attr:boatparty.prep_seconds") prep_s, quantile(0.95, "span_attr:boatparty.waited_seconds") wait_s, quantile(0.95, "span_attr:boatparty.cpu_steal_percent") steal_pct
          '')
          (bars "Sandbox run attempts" "short" "{{project}} {{outcome}}" ''
            sum by (project,outcome) (sum_over_time({"boatparty.runs",${commandStart}}[$__interval]))
          '')
          (bars "Sandbox removals by reason and prior use" "short" "{{project}} {{reason}} {{served}}" ''
            sum by (project,reason,served) (sum_over_time({"boatparty.removals"}[$__interval]))
          '')
        ])
      ];
    };
    Build = {
      title = "Nx and caches";
      sections = [
        (section "Nx" [
          (bars "Tasks by outcome" "short" "{{nx.task.outcome}}" ''
            sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))
          '')
          (spanLines "Nx run time, 95th percentile" "s" "{{host}}" ''
            "span_attr:nx.run.outcome":* | stats by ("resource_attr:host.name") quantile(0.95, duration) p95
              | math p95 / 1e9 as seconds | delete p95 | rename "resource_attr:host.name" as host
          '')
          (linked (
            spanRanks "Slowest Nx runs" "s" "{{host}} {{name}} {{checkout}}" ''
              "span_attr:nx.run.outcome":* | stats by ("resource_attr:host.name",name,"span_attr:process.working_directory",trace_id) max(duration) duration
                | sort by (duration desc) | limit 10 | rename "resource_attr:host.name" as host, "span_attr:process.working_directory" as checkout
                | math duration / 1e9 as seconds | delete duration
            ''
          ))
          (spanRanks "Time spent running each Nx target" "s" "{{target}}" ''
            "span_attr:nx.task.outcome":in(miss,failure,uncacheable) | stats by ("span_attr:nx.task.target") sum(duration) total
              | sort by (total desc) | limit 10 | math total / 1e9 as seconds | delete total | rename "span_attr:nx.task.target" as target
          '')
          (logRanks "Failed Nx tasks" "short" "{{nx.task.project}}:{{nx.task.target}}" ''
            service.name:=nx nx.task.outcome:=failure | stats by (nx.task.project,nx.task.target) count() failures | sort by (failures desc) | limit 10
          '')
        ])
        (section "Caches" [
          (lines "Cache hit rates by host and store" "percentunit" "{{host.name}} {{cache}}" ''
            WITH (
              tasks(outcomes) = sum_over_time({"nx.tasks","nx.task.outcome"=~outcomes}[1h]),
              compiles(outcomes) = increase({"compiler.cache.requests","compiler.cache.outcome"=~outcomes}[1h]),
              lints(levels, outcomes) = increase({"compiler.cache.level.requests","compiler.cache.tool"="clang-tidy-cache","compiler.cache.level"=~levels,"compiler.cache.outcome"=~outcomes}[1h]),
              share(cache, hits, lookups) = label_set(sum by ("host.name") (hits or 0 * lookups) / sum by ("host.name") (lookups), "cache", cache)
            )
            (
              share("Nx local", tasks("local.*"), tasks("local.*|remote.*|miss")),
              share("Nx remote", tasks("remote.*"), tasks("remote.*|miss")),
              share("sccache", compiles("hit"), compiles("hit|miss")),
              share("ctcache", lints(".*", "hit"), lints("local", "hit|miss"))
            )
          '')
          (lines "Derby store hit rate and disk usage" "percentunit" "{{cache.store}} {{figure}}" ''
            (label_set(sum by ("cache.store") (increase_pure({"cache.requests","cache.operation"="get","cache.outcome"="hit"}[1h]) or 0 * increase_pure({"cache.requests","cache.operation"="get"}[1h]))
              / sum by ("cache.store") (increase_pure({"cache.requests","cache.operation"="get","cache.outcome"=~"hit|miss"}[1h])), "figure", "hit rate"),
              label_set(max({"cache.disk.usage"}) / max({"cache.disk.limit"}), "cache.store", "derby", "figure", "disk"))
          '')
          (lines "Derby store latency (p95) and throughput" "s" cacheLegend ''
            histogram_quantile(0.95, sum by (vmrange,"cache.store","cache.operation","cache.outcome") (increase_pure({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h])))
          '')
        ])
      ];
    };
    Infrastructure = {
      title = "Hosts";
      sections = [
        (section "State and resources" [
          (ranks "Uptime and running revision" "s" "{{host.name}} {{revision}}" ''
            label_replace(max by ("host.name","host.image.version") ({"system.uptime"}), "revision", "$1", "host.image.version", "(.{8}).*")
          '')
          (lines "Failed systemd units and OOM kills" "short" "{{host.name}} {{systemd.unit.name}}" ''
            max by ("host.name","systemd.unit.name") ({"systemd.unit.state"})
          '')
          (lines "Memory free and swap in use" "bytes" "{{host.name}} {{figure}}" ''
            (label_set(max by ("host.name") ({"system.linux.memory.available"}) or sum by ("host.name") ({"system.memory.usage",state=~"free|inactive"}), "figure", "free"),
              label_set(sum by ("host.name") ({"system.paging.usage",state="used"}), "figure", "swap"))
          '')
          (lines "Free disk space" "bytes" "{{host.name}} {{mountpoint}}" ''
            max by ("host.name",mountpoint) ({"system.filesystem.usage",state="free",mountpoint=~"/|/home"})
          '')
        ])
      ];
    };
    Services = {
      title = "Agents, MCP and telemetry";
      sections = [
        (section "Telemetry" [
          (ranks "Time since each sender's last sample" "s" "{{service.name}} on {{host.name}}" ''
            sort_desc(time() - max by ("service.name","host.name") (tlast_over_time({__name__=~"otelcol_process_uptime|cache.disk.usage|t3_server_resident_bytes"}[$__range])))
          '')
          (bars "Telemetry delivery failures" "short" "{{service.name}} on {{host.name}}" ''
            sum by ("service.name","host.name") (increase_pure({__name__=~"${undelivered}|t3_otlp_export_attempt_failures_total"}[$__interval]))
          '')
          (records "Errors of services, units and Nx tasks" ''
            severity_number:>=17 | fields _time, _msg, severity_text, host.name, service.name, trace_id, span_id
          '')
        ])
        (section "Agents and MCP" [
          (lines "T3 process CPU in logical cores" "short" "{{host.name}} {{group}}" ''
            sum by ("host.name",group) (t3_process_group_cpu_percent) / 100
          '')
          (bars "Completed agent runs by provider and outcome" "short" "{{provider}} {{outcome}}" ''
            sum by (provider,outcome) (increase_pure(t3_runs_total[$__interval]))
          '')
          (lines "Agent queue wait (p95)" "ms" "{{provider}}" ''
            histogram_quantile(0.95, sum by (provider,le) (increase_pure(t3_run_queue_wait_bucket[1h])))
          '')
          (spanRanks "MCP response time, 95th percentile" "s" "{{service}} {{method}} {{tool}}" ''
            "span_attr:mcp.method.name":* | stats by ("resource_attr:service.name","span_attr:mcp.method.name","span_attr:gen_ai.tool.name") quantile(0.95, duration) p95
              | math p95 / 1e9 as seconds | delete p95 | sort by (seconds desc) | limit 10
              | rename "resource_attr:service.name" as service, "span_attr:mcp.method.name" as method, "span_attr:gen_ai.tool.name" as tool
          '')
          (spanLines "Failed MCP calls" "short" "{{service}} {{error}}" ''
            "span_attr:mcp.method.name":* "span_attr:error.type":* | stats by ("resource_attr:service.name","span_attr:error.type") count() errors
              | rename "resource_attr:service.name" as service, "span_attr:error.type" as error
          '')
        ])
      ];
    };
  };
in
{

  _module.args = { inherit telemetry; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.sandboxVariables = _: {
    OTEL_EXPORTER_OTLP_ENDPOINT = config.local.network.services.${ingress}.url;
    OTEL_EXPORTER_OTLP_TIMEOUT = "2000";
    OTEL_RESOURCE_ATTRIBUTES = "host.name=boat,boat.sandbox.name=$BOATPARTY_MEMBER";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.base =
      { config, pkgs, ... }:
      let
        pressure = lib.head config.local.listeners.node-exporter;
      in
      {
        local.listeners = collectorListener // {
          node-exporter = [ { port = 9100; } ];
        };
        services.prometheus.exporters.node = {
          enable = true;
          listenAddress = pressure.address;
          port = pressure.port;
          extraFlags = [
            "--collector.disable-defaults"
            "--collector.pressure"
          ];
        };
        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = lib.mkMerge [
            (hostCollector config.local config.system.configurationRevision)
            (linuxCollector config.local)
          ];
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
        inherit (config.local.site.network.tailnet) services;
        urls = origins config.local;
        dashboards = pkgs.linkFarm "grafana-dashboards" (
          lib.mapAttrs' (
            folder: view:
            lib.nameValuePair "${folder}/fleet.json" (
              (pkgs.formats.json { }).generate "fleet.json" (dashboard folder view)
            )
          ) views
        );
      in
      {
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
            ${ingress} = [ { port = 4318; } ];
          };
        local.routes.${ingress} = { };

        # --- [SERVICES]

        services = lib.mkMerge [
          (lib.genAttrs stores (name: {
            enable = true;
            package = pkgs.local.${name};
            listenAddress = socket config.local name;
            extraOptions = [ "-http.idleConnTimeout=5m" ];
          }))
          {

            # --- [OPENTELEMETRY_COLLECTOR]

            opentelemetry-collector.settings = {
              receivers."otlp/${ingress}".protocols.http.endpoint = socket config.local ingress;
              service.pipelines = lib.mapAttrs' (signal: lib.nameValuePair "${signal}/${ingress}") (
                pipelines [ "filter" ] (lib.mapAttrs (_: _: [ "otlp/${ingress}" ]) sinks)
              );
            };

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
                auth.disable_login_form = true;
                users.default_theme = theme.polarity;
                database.path = "${dirOf config.services.grafana.settings.server.socket}/grafana.db";
                security.secret_key = "SW2YcwTIb9zpOOhoPsMm";
              };
              provision = {
                enable = true;
                datasources.settings = {
                  prune = true;
                  datasources = [
                    {
                      inherit (datasources.metrics) uid type;
                      name = "VictoriaMetrics";
                      url = urls.victoriametrics;
                      isDefault = true;
                    }
                    {
                      inherit (datasources.logs) uid type;
                      name = "VictoriaLogs";
                      url = urls.victorialogs;
                      jsonData.otelPreset = {
                        enabled = true;
                        tracesDatasourceUid = datasources.traces.uid;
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
                      inherit (datasources.spans) uid type;
                      name = "VictoriaTraces spans";
                      url = urls.victoriatraces;
                    }
                    {
                      inherit (datasources.traces) uid type;
                      name = "VictoriaTraces";
                      url = "${urls.victoriatraces}/select/jaeger";
                      jsonData = {
                        spanBar = {
                          type = "Tag";
                          tag = "nx.task.project";
                        };
                        tracesToLogsV2 = {
                          datasourceUid = datasources.logs.uid;
                          customQuery = true;
                          query = ''trace_id:="''$''${__trace.traceId}" AND span_id:="''$''${__span.spanId}"'';
                        };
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

          }
        ];

        systemd.services.opentelemetry-collector.after = map (name: "${name}.service") stores;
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
        host = hostCollector config.local config.system.configurationRevision;
        inherit (config.launchd.daemons.niks3-auto-upload) serviceConfig;
        uploads = {
          receivers."file_log/uploads" = {
            include = lib.unique [
              serviceConfig.StandardErrorPath
              serviceConfig.StandardOutPath
            ];
            start_at = "beginning";
            storage = "file_storage";
            poll_interval = "1m";
            operators = [
              {
                type = "add";
                field = ''resource["service.name"]'';
                value = "niks3-auto-upload";
              }
              {
                type = "regex_parser";
                regex = "^time=(?P<time>\\S+) level=(?P<level>\\S+)";
                on_error = "send_quiet";
                timestamp = {
                  parse_from = "attributes.time";
                  layout_type = "gotime";
                  layout = "2006-01-02T15:04:05.999999999Z07:00";
                  drop_field = true;
                };
                severity = niks3Severity;
              }
            ];
          };
          service.pipelines.logs.receivers = host.service.pipelines.logs.receivers ++ [
            "file_log/uploads"
          ];
        };
        settings = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (lib.recursiveUpdate host uploads);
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
        home.sessionVariables = telemetry osConfig.local;
      };
  };
}
