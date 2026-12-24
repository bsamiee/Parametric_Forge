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
  ignoredServices = "^(buildx|core:.*)$";
  allowedMetrics =
    lib.concatMap (view: view.metrics or [ ]) (lib.concatMap (view: view.panels) (lib.attrValues views))
    ++ [ "system.cpu.logical.count" ]
    |> lib.unique;
  metricPattern = "^(${lib.concatMapStringsSep "|" lib.escapeRegex allowedMetrics})$";
  niks3Severity = {
    parse_from = "attributes.level";
    overwrite_text = true;
    drop_field = true;
  };
  hostCollector =
    local:
    let
      inherit (endpoints local) logs metrics traces;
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
        file_stats.include = "/etc/configuration-revision/*";
        otlp.protocols.http.endpoint = socket local "opentelemetry-collector";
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
          metric_conditions = [ "not IsMatch(metric.name, ${builtins.toJSON metricPattern})" ];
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
            key = "signal_to_metrics.service.instance.id";
            action = "delete";
          }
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
          metrics.readers = [
            {
              periodic.exporter.otlp = {
                protocol = "http/protobuf";
                endpoint = metrics;
              };
            }
          ];
        };
        pipelines = {
          logs = {
            receivers = [ "otlp" ];
            processors = [
              "filter"
              "resource"
            ];
            exporters = [ "otlp_http/logs" ];
          };
          metrics = {
            receivers = [
              "file_stats"
              "host_metrics"
              "otlp"
            ];
            processors = [
              "filter"
              "resource"
            ];
            exporters = [ "otlp_http" ];
          };
          traces = {
            receivers = [ "otlp" ];
            processors = [
              "filter"
              "resource"
            ];
            exporters = [ "otlp_http" ];
          };
        };
      };
    };

  # --- [LINUX_COLLECTOR] ----------------------------------------------------------------

  pressureResources = [
    "cpu"
    "io"
    "memory"
  ];
  pressures =
    lib.mapCartesianProduct
      (
        { resource, kind }:
        {
          inherit resource kind;
          name = "system.${resource}.linux.pressure.${kind}_time";
        }
      )
      {
        resource = pressureResources;
        kind = [
          "some"
          "full"
        ];
      };
  pressureNames = map (entry: entry.name) pressures;
  linuxCollector = {
    receivers = {
      host_metrics.scrapers.memory.metrics."system.linux.memory.available".enabled = true;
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
      file_log = {
        include = map (resource: "/proc/pressure/${resource}") pressureResources ++ [
          "/sys/fs/cgroup/**/*.service/cpu.stat"
        ];
        exclude = [ "/sys/fs/cgroup/**/*.service/**/*.service/cpu.stat" ];
        include_file_path = true;
        operators =
          lib.mapAttrsToList
            (name: expression: {
              type = "add";
              "if" = ''attributes["log.file.name"] == "cpu.stat"'';
              field = ''attributes["${name}"]'';
              value = "EXPR(${expression})";
            })
            {
              "systemd.unit.name" = ''split(attributes["log.file.path"], "/")[-2]'';
              "cpu.mode" = ''split(body, "_")[0]'';
            };
        start_at = "beginning";
        on_truncate = "read_whole_file";
        poll_interval = "1m";
      };
    };
    connectors.signal_to_metrics.logs =
      map (
        {
          name,
          resource,
          kind,
        }:
        {
          inherit name;
          unit = "s";
          conditions = [
            ''log.attributes["log.file.name"] == "${resource}" and HasPrefix(log.body, "${kind} ")''
          ];
          gauge.value = ''Double(ExtractPatterns(log.body, "total=(?P<total>[0-9]+)")["total"]) / 1000000.0'';
        }
      ) pressures
      ++ [
        {
          name = "systemd.service.cpu.time";
          unit = "us";
          attributes = [
            { key = "systemd.unit.name"; }
            { key = "cpu.mode"; }
          ];
          conditions = [ ''HasPrefix(log.body, "user_usec ") or HasPrefix(log.body, "system_usec ")'' ];
          gauge.value = ''Int(Split(log.body, " ")[1])'';
        }
      ];
    service.pipelines = {
      logs.receivers = [ "journald" ];
      metrics.receivers = [ "signal_to_metrics" ];
      "logs/kernel" = {
        receivers = [ "file_log" ];
        exporters = [ "signal_to_metrics" ];
      };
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
  metricPanel =
    query: shape: metrics: title: unit: legendFormat: expr:
    panel "metrics" query shape title unit legendFormat expr // { inherit metrics; };
  lines = metricPanel { } shapes.lines;
  bars = metricPanel { } shapes.bars;
  ranks = metricPanel { instant = true; } shapes.ranks;
  logBars = panel "logs" { queryType = "statsRange"; } shapes.bars;
  logRanks = panel "logs" { queryType = "stats"; } shapes.ranks;
  records = title: panel "logs" { queryType = "instant"; } shapes.records title "short" "";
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
        removeAttrs view [ "metrics" ]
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
  inputKinds = [
    "project"
    "dependencies"
    "packages"
    "workspace"
    "environment"
  ];
  cacheLegend = "{{cache.operation}} {{cache.outcome}}";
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
  views = {
    Build = {
      title = "Nx and caches";
      panels = [
        (bars [ "nx.tasks" ] "Tasks by outcome" "short" "{{nx.task.outcome}}" ''
          sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))
        '')
        (lines
          [
            "nx.tasks"
            "compiler.cache.requests"
          ]
          "Lookups each cache answers, by hour"
          "percentunit"
          "{{host.name}} {{cache}}"
          ''
            WITH (
              tasks(outcomes) = sum_over_time({"nx.tasks","nx.task.outcome"=~outcomes}[1h]),
              compiles(outcomes) = increase({"compiler.cache.requests","compiler.cache.outcome"=~outcomes}[1h]),
              share(cache, hits, lookups) = label_set(sum by ("host.name") (hits or 0 * lookups) / sum by ("host.name") (lookups), "cache", cache)
            )
            (
              share("Nx on this host", tasks("local.*"), tasks("local.*|remote.*|miss")),
              share("Nx remote", tasks("remote.*"), tasks("remote.*|miss")),
              share("compiler", compiles("hit"), compiles("hit|miss"))
            )
          ''
        )
        (spanRanks "Tasks that ran for a new value of each kind of input" "short" "{{__name__}}" ''
          "span_attr:nx.task.outcome":=miss "span_attr:nx.task.input.project":* NOT "span_attr:nx.task.forwarded":=true
            | stats by ("span_attr:nx.task.project","span_attr:nx.task.target","span_attr:nx.task.configuration") count() runs, count_uniq("span_attr:nx.task.hash") keys, ${
              lib.concatMapStringsSep ", " (
                kind: ''count_uniq("span_attr:nx.task.input.${kind}") ${kind}''
              ) inputKinds
            }
            | math runs - keys as "none, the key had run before", ${
              lib.concatMapStringsSep ", " (kind: "max(${kind} - 1, 0) as ${kind}") inputKinds
            }
            | stats ${
              lib.concatMapStringsSep ", " (kind: ''sum("${kind}") "${kind}"'') (
                [ "none, the key had run before" ] ++ inputKinds
              )
            }
        '')
        (ranks [ "compiler.cache.requests" ] "Compiler cache misses and refusals" "short"
          "{{compiler.cache.outcome}} {{compiler.cache.subject}}"
          ''
            topk(10, sum by ("compiler.cache.outcome","compiler.cache.subject") (increase({"compiler.cache.requests","compiler.cache.outcome"!="hit"}[$__range])))
          ''
        )
        (logRanks "Tasks that failed again with nothing changed" "short"
          "{{nx.task.project}}:{{nx.task.target}}"
          ''
            service.name:=nx nx.task.hash:* NOT nx.task.forwarded:=true | stats by (nx.task.project,nx.task.target,nx.task.hash) count() runs | math runs - 1 as repeats
              | filter repeats:>0 | stats by (nx.task.project,nx.task.target) sum(repeats) repeats | sort by (repeats desc) | limit 10
          ''
        )
        (ranks [ "nx.task.duration" ] "Time spent running each target" "s" "{{nx.task.target}}" ''
          topk(10, sum by ("nx.task.target") (sum_over_time({"nx.task.duration_sum"}[$__range])))
        '')
        (bars [ "nx.run.duration" ] "Run time by outcome" "s" "{{nx.run.outcome}}" ''
          sum by ("nx.run.outcome") (sum_over_time({"nx.run.duration_sum","nx.run.role"!="worker"}[$__interval]))
        '')
        (linked (
          spanRanks "Slowest Nx runs" "s" "{{host}} {{name}} {{checkout}}" ''
            "span_attr:nx.run.outcome":* NOT "span_attr:nx.run.role":=worker | stats by ("resource_attr:host.name",name,"span_attr:process.working_directory",trace_id) max(duration) duration
              | sort by (duration desc) | limit 10 | rename "resource_attr:host.name" as host, "span_attr:process.working_directory" as checkout
              | math duration / 1e9 as seconds | delete duration
          ''
        ))
        (spanRanks "CPU time of Nx commands on Linux, compiler servers apart" "s" "{{host}} {{name}}" ''
          "span_attr:process.cpu.time":* | stats by ("resource_attr:host.name",name) sum("span_attr:process.cpu.time") cpu
            | sort by (cpu desc) | limit 10 | rename "resource_attr:host.name" as host
        '')
        (logRanks "Failed tasks" "short" "{{nx.task.project}}:{{nx.task.target}}" ''
          service.name:=nx nx.task.outcome:=failure NOT nx.task.forwarded:=true | stats by (nx.task.project,nx.task.target) count() failures | sort by (failures desc) | limit 10
        '')
        (bars
          [
            "cache.requests"
            "cache.remote.duration"
            "cache.fill.coalesced"
            "cache.upload.retries"
          ]
          "Nx cache requests, and transfers with object storage"
          "short"
          cacheLegend
          ''
            (
              sum by ("cache.operation","cache.outcome") (increase_pure({__name__=~"cache.requests|cache.remote.duration_count"}[$__interval])),
              label_set(sum(increase_pure({"cache.fill.coalesced"}[$__interval])) > 0, "cache.operation", "fill", "cache.outcome", "coalesced"),
              label_set(sum(increase_pure({"cache.upload.retries"}[$__interval])) > 0, "cache.operation", "upload", "cache.outcome", "retried")
            )
          ''
        )
        (bars
          [
            "cache.io"
            "cache.remote.io"
          ]
          "Nx cache bytes delivered, stored and discarded"
          "bytes"
          cacheLegend
          ''
            sum by ("cache.operation","cache.outcome") (increase_pure({__name__=~"cache.io|cache.remote.io"}[$__interval])) > 0
          ''
        )
        (lines
          [
            "http.server.request.duration"
            "cache.first_byte.duration"
          ]
          "Nx cache response time through the last byte, and to the first, 95th percentile"
          "s"
          cacheLegend
          ''
            (histogram_quantile(0.95, sum by (le,"cache.operation","cache.outcome") (increase_pure({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h]))),
              label_replace(histogram_quantile(0.95, sum by (le,"cache.tier") (increase_pure({"cache.first_byte.duration_bucket"}[1h]))), "cache.outcome", "first byte from $1", "cache.tier", "(.+)"))
          ''
        )
        (lines
          [
            "cache.disk.usage"
            "cache.disk.unpersisted"
            "cache.disk.limit"
          ]
          "Nx cache disk in use"
          "percentunit"
          "{{host.name}} {{share}}"
          ''
            WITH (
              limit = max by ("host.name") ({"cache.disk.limit"})
            )
            (
              label_set(max by ("host.name") ({"cache.disk.usage"}) / limit, "share", "total"),
              label_set(max by ("host.name") ({"cache.disk.unpersisted"}) / limit, "share", "unpersisted")
            )
          ''
        )
        (lines [ "cache.upload.queue.depth" ] "Nx uploads waiting for object storage" "short"
          "{{host.name}}"
          ''
            max by ("host.name") ({"cache.upload.queue.depth"})
          ''
        )
      ];
    };
    Infrastructure = {
      title = "Hosts";
      panels = [
        (ranks
          [
            "file.mtime"
            "system.uptime"
          ]
          "Uptime and running revision"
          "s"
          "{{host.name}} {{file.name}}"
          ''
            ({"file.mtime"} >= bool 0) * on ("host.name") group_left() max by ("host.name") ({"system.uptime"})
          ''
        )
        (logBars "Processes the kernel or systemd-oomd killed for memory" "short"
          "{{host.name}} {{service.name}}"
          ''
            service.name:in(kernel,systemd-oomd) ("Killed process" or "for killing") | stats by (host.name,service.name) count() kills
          ''
        )
        (lines [ "system.cpu.time" ] "CPU in use" "percentunit" "{{host.name}}" ''
          sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"}))
        '')
        (lines pressureNames "Time work stalled for CPU, memory or I/O on Linux" "percentunit"
          "{{host.name}} {{resource}}"
          ''
            max by ("host.name",resource) (label_replace(rate({__name__=~"${lib.concatStringsSep "|" pressureNames}"}) keep_metric_names, "resource", "$1 $2", "__name__", "system.(.+).linux.pressure.(.+)_time"))
          ''
        )
        (lines [ "system.cpu.load_average.1m" ] "Load per logical CPU" "short" "{{host.name}}" ''
          max by ("host.name") ({"system.cpu.load_average.1m"})
        '')
        (lines
          [
            "system.linux.memory.available"
            "system.memory.usage"
          ]
          "Memory free to start more work"
          "bytes"
          "{{host.name}}"
          ''
            max by ("host.name") ({"system.linux.memory.available"}) or sum by ("host.name") ({"system.memory.usage",state=~"free|inactive"})
          ''
        )
        (lines [ "system.paging.usage" ] "Swap in use" "bytes" "{{host.name}}" ''
          sum by ("host.name") ({"system.paging.usage",state="used"})
        '')
        (lines [ "system.filesystem.usage" ] "Free disk space" "bytes" "{{host.name}} {{mountpoint}}" ''
          max by ("host.name",mountpoint) ({"system.filesystem.usage",state="free",mountpoint=~"/|/home"})
        '')
        (lines [ "system.disk.io" ] "Busiest disk throughput" "Bps" "{{host.name}} {{direction}}" ''
          max by ("host.name",direction) (rate({"system.disk.io"}))
        '')
        (lines [ "system.network.io" ] "Busiest network interface" "Bps" "{{host.name}} {{direction}}" ''
          max by ("host.name",direction) (rate({"system.network.io"}))
        '')
        (logBars "Nix cache uploads, and paths never queued" "short" "{{host.name}} {{event}}" ''
          service.name:="niks3-auto-upload" | unpack_logfmt | extract_regexp "^(?P<event>Upload (complete|failed)|Not queueing path|Failed to fetch cache config|Server seems unavailable)" from msg | filter event:* | stats by (host.name,event) count() events
        '')
        (records "Failed units" ''
          syslog.identifier:=systemd "Failed with result" !~"^run-" | fields _time, _msg, severity_text, host.name, service.name
        '')
      ];
    };
    Services = {
      title = "Agents and telemetry";
      panels = [
        (ranks
          [
            "cache.disk.usage"
            "t3_server_resident_bytes"
          ]
          "Time since each sender's last sample"
          "s"
          "{{service.name}} on {{host.name}}"
          ''
            sort_desc(time() - max by ("service.name","host.name") (tlast_over_time({__name__=~"otelcol_process_uptime|cache.disk.usage|t3_server_resident_bytes"}[$__range])))
          ''
        )
        (bars [ "t3_otlp_export_attempt_failures_total" ] "Telemetry each sender failed to deliver" "short"
          "{{service.name}} on {{host.name}}"
          ''
            sum by ("service.name","host.name") (increase_pure({__name__=~"${undelivered}|t3_otlp_export_attempt_failures_total"}[$__interval]))
          ''
        )
        (bars [ "t3_runs_total" ] "Agent runs by provider and outcome" "short" "{{provider}} {{outcome}}" ''
          sum by (provider,outcome) (increase_pure(t3_runs_total[$__interval]))
        '')
        (lines [ "t3_run_queue_wait" ] "Wait before a run starts, 95th percentile" "ms" "{{provider}}" ''
          histogram_quantile(0.95, sum by (provider,le) (increase_pure(t3_run_queue_wait_bucket[1h])))
        '')
        (lines [ "t3_process_group_resident_bytes" ] "Agent process memory" "bytes"
          "{{host.name}} {{group}}"
          ''
            max by ("host.name",group) (t3_process_group_resident_bytes)
          ''
        )
        (lines [ "process.memory.usage" ] "Memory by service" "bytes" "{{host.name}} {{service.name}}" ''
          max by ("host.name","service.name") ({"process.memory.usage"})
        '')
        (lines
          [
            "systemd.service.cpu.time"
            "process.cpu.time"
          ]
          "CPU cores in use by systemd unit, or by program where it reports itself"
          "short"
          "{{host.name}} {{unit}}"
          ''
            topk_max(10, sum by ("host.name",unit) (label_replace(rate({"systemd.service.cpu.time"}) / 1e6, "unit", "$1", "systemd.unit.name", "(.+)[.]service")
              or label_replace(rate({"process.cpu.time"}), "unit", "$1", "service.name", "(.+)")))
          ''
        )
        (ranks [ "mcp.server.operation.duration" ] "MCP response time, 95th percentile" "s"
          "{{service.name}} {{mcp.method.name}} {{gen_ai.tool.name}}"
          ''
            topk(10, histogram_quantile(0.95, sum by (le,"service.name","mcp.method.name","gen_ai.tool.name") (increase_pure({"mcp.server.operation.duration_bucket"}[$__range]))))
          ''
        )
        (bars [ "mcp.server.operation.duration" ] "Failed MCP calls" "short"
          "{{service.name}} {{error.type}}"
          ''
            sum by ("service.name","error.type") (increase_pure({"mcp.server.operation.duration_count","error.type"!=""}[$__interval]))
          ''
        )
        (records "Errors of services, units and Nx tasks" ''
          severity_number:>=17 | fields _time, _msg, severity_text, host.name, service.name, trace_id, span_id
        '')
      ];
    };
  };
in
{

  _module.args = { inherit telemetry; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [GENERIC]

    generic.base =
      { config, ... }:
      {
        environment.etc."configuration-revision/${config.system.configurationRevision}".text = "";
      };

    # --- [NIXOS]

    nixos.base =
      { config, pkgs, ... }:
      {
        local.listeners = collectorListener;
        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = lib.mkMerge [
            (hostCollector config.local)
            linuxCollector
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
        inherit (config.local) host;
        inherit (config.local.site.network.tailnet) services;
        urls = origins config.local;
        grafanaKeyPath = "${config.services.grafana.dataDir}/secret-key";
        dashboards = pkgs.linkFarm "grafana-dashboards" (
          lib.mapAttrs' (
            folder: view:
            lib.nameValuePair "${folder}/fleet.json" (
              (pkgs.formats.json { }).generate "fleet.json" (dashboard folder view)
            )
          ) views
          // lib.genAttrs' stores (
            name:
            lib.nameValuePair "Services/${name}.json" "${
              config.services.${name}.package.src
            }/dashboards/vm/${name}.json"
          )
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

        services = lib.mkMerge [
          (lib.genAttrs stores (name: {
            enable = true;
            package = pkgs.local.${name};
            listenAddress = socket config.local name;
            extraOptions = [ "-http.idleConnTimeout=5m" ];
          }))
          {

            # --- [VICTORIAMETRICS]

            victoriametrics.prometheusConfig.scrape_configs = map (name: {
              job_name = name;
              static_configs = [
                {
                  targets = [ (socket config.local name) ];
                  labels.instance = host.name;
                }
              ];
            }) stores;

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
                security.secret_key = "$__file{${grafanaKeyPath}}";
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

        systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkBefore [
          (lib.getExe ensureGrafanaKey)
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
        host = hostCollector config.local;
        uploadLogs =
          let
            service = config.launchd.daemons.niks3-auto-upload.serviceConfig or { };
          in
          lib.filter (path: path != null) [
            (service.StandardErrorPath or null)
            (service.StandardOutPath or null)
          ]
          |> lib.unique;
        darwinCollector = lib.optionalAttrs (uploadLogs != [ ]) {
          receivers."file_log/uploads" = {
            include = uploadLogs;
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
        settings = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (
          lib.recursiveUpdate host darwinCollector
        );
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
