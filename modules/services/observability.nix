{
  config,
  lib,
  secretName,
  webPorts,
  ...
}:
let
  inherit (config.local) network theme;
  inherit (config.local.secrets) refs;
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

  # --- [COLLECTORS] ---------------------------------------------------------------------

  collectorListener.opentelemetry-collector = [ { port = 14318; } ];
  ingress = "otlp";
  ingressToken = "OTLP_TOKEN";
  ignoredServices = "^(buildx|core:.*)$";
  compilations = "compiler.cache.requests";
  readMetrics =
    lib.concatMap (view: view.panels) (lib.attrValues views)
    |> lib.concatMap (panel: lib.catAttrs "expr" panel.targets)
    |> lib.concatLines;
  niks3Severity = {
    parse_from = "attributes.level";
    overwrite_text = true;
    drop_field = true;
  };
  delivery = {
    retry_on_failure.max_elapsed_time = 0;
    sending_queue = {
      queue_size = lib.fromHexString "7fffffffffffffff";
      storage = "file_storage";
      batch = { };
    };
  };
  sinks = {
    logs = "otlp_http/logs";
    metrics = "otlp_http";
    traces = "otlp_http";
  };
  from = receiver: lib.mapAttrs (_: _: [ receiver ]) sinks;
  queue = directory: {
    file_storage = {
      inherit directory;
      create_directory = true;
      compaction = {
        inherit directory;
        on_rebound = true;
      };
    };
  };
  processors = host: {
    filter = {
      log_conditions = [ ''IsMatch(resource.attributes["service.name"], "${ignoredServices}")'' ];
      metric_conditions = [
        "metric.name != \"system.cpu.logical.count\" and Index(${builtins.toJSON readMetrics}, metric.name) < 0"
      ];
      trace_conditions = [
        ''IsMatch(resource.attributes["service.name"], "${ignoredServices}")''
        "span.status.code != STATUS_CODE_ERROR and Len(span.events) == 0 and span.end_time_unix_nano - span.start_time_unix_nano < 10000000"
      ];
    };
    transform.metric_statements = [
      ''convert_gauge_to_sum("cumulative", true) where metric.name == "${compilations}"''
    ];
    cumulative_to_delta = {
      include = {
        metrics = [ compilations ];
        match_type = "strict";
      };
      max_staleness = 0;
    };
    resource.attributes = [
      {
        key = "host.name";
        value = host;
        action = "upsert";
      }
      {
        key = "signal_to_metrics.service.instance.id";
        action = "delete";
      }
    ];
  };
  pipelines =
    receivers: named: exporters:
    lib.mapAttrs
      (signal: counted: {
        receivers = receivers.${signal};
        processors = [ "filter" ] ++ counted ++ named;
        exporters = [ exporters.${signal} ];
      })
      {
        logs = [ ];
        traces = [ ];
        metrics = [
          "transform"
          "cumulative_to_delta"
        ];
      };
  hostCollector =
    local:
    let
      inherit (endpoints local) logs metrics traces;
    in
    {
      extensions = queue "/var/lib/opentelemetry-collector";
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
      processors = processors local.host.name;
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
        pipelines = pipelines {
          logs = [ "otlp" ];
          metrics = [
            "file_stats"
            "host_metrics"
            "otlp"
          ];
          traces = [ "otlp" ];
        } [ "resource" ] sinks;
      };
    };
  sandboxCollector = {
    extensions = queue "\${env:HOME}/.local/state/opentelemetry-collector";
    receivers.otlp.protocols.http.endpoint =
      "${loopback}:${toString (lib.head collectorListener.opentelemetry-collector).port}";
    processors = lib.recursiveUpdate (processors "boat") {
      cumulative_to_delta.initial_value = "keep";
    };
    exporters.otlp_http = delivery // {
      endpoint = network.services.${ingress}.url;
      headers.Authorization = "Bearer \${env:${ingressToken}}";
    };
    service = {
      extensions = [ "file_storage" ];
      telemetry.metrics.level = "none";
      pipelines = pipelines (from "otlp") [ "resource" ] (lib.mapAttrs (_: _: "otlp_http") sinks);
    };
  };
  runRecords = stateHome: {
    receivers."file_log/runs" = {
      include = [ "${stateHome}/boatparty/runs.jsonl" ];
      storage = "file_storage";
      operators = [
        {
          type = "add";
          field = ''resource["service.name"]'';
          value = "boatparty";
        }
        {
          type = "regex_parser";
          regex = ''"at":"(?P<at>[^"]+)"'';
          timestamp = {
            parse_from = "attributes.at";
            layout_type = "gotime";
            layout = "2006-01-02T15:04:05Z07:00";
            drop_field = true;
          };
        }
      ];
    };
    service.pipelines.logs.receivers = [ "file_log/runs" ];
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
          "/sys/fs/cgroup/**/app.slice/*.slice/cpu.stat"
        ];
        exclude = [ "/sys/fs/cgroup/**/user@*.service/cpu.stat" ];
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
  lines = panel "metrics" { } shapes.lines;
  bars = panel "metrics" { } shapes.bars;
  ranks = panel "metrics" { instant = true; } shapes.ranks;
  logBars = panel "logs" { queryType = "statsRange"; } shapes.bars;
  logLines = panel "logs" { queryType = "statsRange"; } shapes.lines;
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
  measures = {
    load = lines "Load per logical CPU" "short" "{{host.name}}" ''
      max by ("host.name") ({"system.cpu.load_average.1m"})
    '';
    stalled =
      lines "Time work stalled for CPU, memory or I/O on Linux" "percentunit" "{{host.name}} {{resource}}"
        ''
          max by ("host.name",resource) (label_replace(rate({__name__=~"${lib.concatStringsSep "|" pressureNames}"}) keep_metric_names, "resource", "$1 $2", "__name__", "system.(.+).linux.pressure.(.+)_time"))
        '';
    busy = lines "CPU in use" "percentunit" "{{host.name}}" ''
      sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"}))
    '';
    units =
      lines "CPU cores in use by systemd unit, or by program where it reports itself" "short"
        "{{host.name}} {{unit}}"
        ''
          topk_max(10, sum by ("host.name",unit) (label_replace(rate({"systemd.service.cpu.time"}) / 1e6, "unit", "$1", "systemd.unit.name", "(.+)[.](?:service|slice)")
            or label_replace(rate({"process.cpu.time"}), "unit", "$1", "service.name", "(.+)")))
        '';
    lookups = lines "Lookups each cache answers, by hour" "percentunit" "{{host.name}} {{cache}}" ''
      WITH (
        tasks(outcomes) = sum_over_time({"nx.tasks","nx.task.outcome"=~outcomes}[1h]),
        compiles(outcomes) = sum_over_time({"${compilations}","compiler.cache.outcome"=~outcomes}[1h]),
        share(cache, hits, lookups) = label_set(sum by ("host.name") (hits or 0 * lookups) / sum by ("host.name") (lookups), "cache", cache)
      )
      (
        share("Nx on this host", tasks("local.*"), tasks("local.*|remote.*|miss")),
        share("Nx remote", tasks("remote.*"), tasks("remote.*|miss")),
        share("compiler", compiles("hit"), compiles("hit|miss"))
      )
    '';
  };
  runs = pipes: ''
    service.name:=boatparty | uniq by (_time, _msg, host.name) | unpack_json | ${pipes}
  '';
  projects = usage: ''
    ${usage} by (project) (label_replace({"boat.sandbox.cpu.utilization"}, "project", "$1", "boat.sandbox.label.boatparty.project", "(.*)"))
  '';
  alert = signal: query: from: title: expr: {
    inherit title;
    uid = builtins.hashString "md5" title;
    condition = "C";
    noDataState = "OK";
    data = [
      {
        refId = "A";
        datasourceUid = datasources.${signal}.uid;
        relativeTimeRange = {
          inherit from;
          to = 0;
        };
        model = query // {
          inherit expr;
          refId = "A";
        };
      }
    ]
    ++
      lib.mapAttrsToList
        (refId: model: {
          inherit refId;
          datasourceUid = "__expr__";
          model = model // {
            inherit refId;
          };
        })
        {
          B = {
            type = "reduce";
            expression = "A";
            reducer = "count";
          };
          C = {
            type = "threshold";
            expression = "B";
            conditions = [
              {
                evaluator = {
                  type = "gt";
                  params = [ 0 ];
                };
              }
            ];
          };
        };
  };
  hours = count: count * 3600;
  alerts = [
    (alert "metrics" { instant = true; } (hours 1) "A sandbox ran an hour with nothing to do" ''
      count_over_time(({"boat.sandbox.cpu.utilization"} < 0.05)[1h:1m]) >= 55
    '')
    (alert "metrics" { instant = true; } (hours 1) "Boat machine time ends before the plan renews" ''
      {"boat.account.credit.balance"} / -deriv({"boat.account.credit.balance"}[1d]) < tmax_over_time({"boat.account.credit.balance"}[31d]) + 31 * 86400 - time()
    '')
    (alert "logs" { queryType = "stats"; } (hours 6) "A run waited for a sandbox start" (
      runs "filter queued_seconds:>0 | stats count() runs | filter runs:>0"
    ))
    (alert "logs" { queryType = "stats"; } (hours 168)
      "Sandbox starts take half again as long as this week's"
      (
        runs "filter started_member:=true reclaimed:!=true | stats quantile(0.5, prep_seconds) if (_time:1d) today, quantile(0.5, prep_seconds) week | math today / week as growth | filter growth:>1.5"
      )
    )
    (alert "logs" { queryType = "stats"; } (hours 6) "A sandbox failed, degraded or ran out of memory"
      ''
        service.name:in(boat,boatparty) | uniq by (_time, _msg) | unpack_json | filter event.name:in(sandbox.error,sandbox.degraded) or failed_step:* or resources.oom_kills_since_last_run:>0 | stats count() failures | filter failures:>0
      ''
    )
  ];
  views = {
    Compute = {
      title = "Hosts against sandboxes";
      panels = [
        measures.load
        measures.stalled
        measures.busy
        measures.units
        (spanLines "Nx run time, 95th percentile" "s" "{{host}}" ''
          "span_attr:nx.run.outcome":* | stats by ("resource_attr:host.name") quantile(0.95, duration) p95
            | math p95 / 1e9 as seconds | delete p95 | rename "resource_attr:host.name" as host
        '')
        measures.lookups
        (spanLines "Wait from a thread's launch to its agent" "s" "{{host}} {{__name__}}" ''
          name:="ThreadLaunchService.prepareInBackground" | stats by ("resource_attr:host.name") quantile(0.5, duration) p50, quantile(0.9, duration) p90
            | math p50 / 1e9 as median, p90 / 1e9 as "90th percentile" | delete p50, p90 | rename "resource_attr:host.name" as host
        '')
        (logLines "Time before a sandbox runs its command, median by how it started" "s"
          "{{host.name}} {{__name__}}"
          (
            runs ''stats by (host.name) quantile(0.5, prep_seconds) if (started_member:=true resumed:!=true) created, quantile(0.5, prep_seconds) if (resumed:=true reclaimed:!=true) "new machine", quantile(0.5, prep_seconds) if (reclaimed:=true) "kept machine", quantile(0.5, prep_seconds) if (started_member:!=true) running''
          )
        )
        (lines "Sandboxes running, by project" "short" "{{project}}" (projects "count"))
        (lines "CPU in use across sandboxes, by project" "percentunit" "{{project}}" (projects "avg"))
        (lines "Boat machine time left" "s" "included and bought" ''
          {"boat.account.credit.balance"}
        '')
        (logBars "Sandbox events" "short" "{{event.name}}" ''
          service.name:=boat event.name:* | stats by (event.name) count() events
        '')
      ];
    };
    Build = {
      title = "Nx and caches";
      panels = [
        (bars "Tasks by outcome" "short" "{{nx.task.outcome}}" ''
          sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))
        '')
        measures.lookups
        (spanRanks "Tasks that ran for a new value of each kind of input" "short" "{{__name__}}" ''
          "span_attr:nx.task.outcome":=miss "span_attr:nx.task.input.project":*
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
        (ranks "Compiler cache misses and refusals" "short"
          "{{compiler.cache.outcome}} {{compiler.cache.subject}}"
          ''
            topk(10, sum by ("compiler.cache.outcome","compiler.cache.subject") (sum_over_time({"${compilations}","compiler.cache.outcome"!="hit"}[$__range])))
          ''
        )
        (logRanks "Tasks that failed again with nothing changed" "short"
          "{{nx.task.project}}:{{nx.task.target}}"
          ''
            service.name:=nx nx.task.hash:* | stats by (nx.task.project,nx.task.target,nx.task.hash) count() runs | math runs - 1 as repeats
              | filter repeats:>0 | stats by (nx.task.project,nx.task.target) sum(repeats) repeats | sort by (repeats desc) | limit 10
          ''
        )
        (ranks "Time spent running each target" "s" "{{nx.task.target}}" ''
          topk(10, sum by ("nx.task.target") (sum_over_time({"nx.task.duration_sum"}[$__range])))
        '')
        (bars "Run time by outcome" "s" "{{nx.run.outcome}}" ''
          sum by ("nx.run.outcome") (sum_over_time({"nx.run.duration_sum"}[$__interval]))
        '')
        (linked (
          spanRanks "Slowest Nx runs" "s" "{{host}} {{name}} {{checkout}}" ''
            "span_attr:nx.run.outcome":* | stats by ("resource_attr:host.name",name,"span_attr:process.working_directory",trace_id) max(duration) duration
              | sort by (duration desc) | limit 10 | rename "resource_attr:host.name" as host, "span_attr:process.working_directory" as checkout
              | math duration / 1e9 as seconds | delete duration
          ''
        ))
        (spanRanks "CPU time of Nx commands on Linux, compiler servers apart" "s" "{{host}} {{name}}" ''
          "span_attr:process.cpu.time":* | stats by ("resource_attr:host.name",name) sum("span_attr:process.cpu.time") cpu
            | sort by (cpu desc) | limit 10 | rename "resource_attr:host.name" as host
        '')
        (logRanks "Failed tasks" "short" "{{nx.task.project}}:{{nx.task.target}}" ''
          service.name:=nx nx.task.outcome:=failure | stats by (nx.task.project,nx.task.target) count() failures | sort by (failures desc) | limit 10
        '')
        (bars "Nx cache requests" "short" cacheLegend ''
          sum by ("cache.operation","cache.outcome") (increase_pure({"cache.requests"}[$__interval]))
        '')
        (bars "Nx cache bytes read and written" "bytes" cacheLegend ''
          sum by ("cache.operation","cache.outcome") (increase_pure({"cache.io"}[$__interval])) > 0
        '')
        (lines "Nx cache response time through the last byte, and to the first, 95th percentile" "s"
          cacheLegend
          ''
            (histogram_quantile(0.95, sum by (le,"cache.operation","cache.outcome") (increase_pure({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h]))),
              label_set(histogram_quantile(0.95, sum by (le) (increase_pure({"cache.first_byte.duration_bucket"}[1h]))), "cache.operation", "get", "cache.outcome", "first byte"))
          ''
        )
        (lines "Nx cache disk in use" "percentunit" "{{host.name}}" ''
          max by ("host.name") ({"cache.disk.usage"}) / max by ("host.name") ({"cache.disk.limit"})
        '')
      ];
    };
    Infrastructure = {
      title = "Hosts";
      panels = [
        (ranks "Uptime and running revision" "s" "{{host.name}} {{file.name}}" ''
          ({"file.mtime"} >= bool 0) * on ("host.name") group_left() max by ("host.name") ({"system.uptime"})
        '')
        (logBars "Processes the kernel or systemd-oomd killed for memory" "short"
          "{{host.name}} {{service.name}}"
          ''
            service.name:in(kernel,systemd-oomd) ("Killed process" or "for killing") | stats by (host.name,service.name) count() kills
          ''
        )
        measures.busy
        measures.stalled
        measures.load
        (lines "Memory free to start more work" "bytes" "{{host.name}}" ''
          max by ("host.name") ({"system.linux.memory.available"}) or sum by ("host.name") ({"system.memory.usage",state=~"free|inactive"})
        '')
        (lines "Swap in use" "bytes" "{{host.name}}" ''
          sum by ("host.name") ({"system.paging.usage",state="used"})
        '')
        (lines "Free disk space" "bytes" "{{host.name}} {{mountpoint}}" ''
          max by ("host.name",mountpoint) ({"system.filesystem.usage",state="free",mountpoint=~"/|/home"})
        '')
        (lines "Busiest disk throughput" "Bps" "{{host.name}} {{direction}}" ''
          max by ("host.name",direction) (rate({"system.disk.io"}))
        '')
        (lines "Busiest network interface" "Bps" "{{host.name}} {{direction}}" ''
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
        (ranks "Time since each sender's last sample" "s" "{{service.name}} on {{host.name}}" ''
          sort_desc(time() - max by ("service.name","host.name") (tlast_over_time({__name__=~"otelcol_process_uptime|cache.disk.usage|t3_server_resident_bytes"}[$__range])))
        '')
        (bars "Telemetry each sender failed to deliver" "short" "{{service.name}} on {{host.name}}" ''
          sum by ("service.name","host.name") (increase_pure({__name__=~"${undelivered}|t3_otlp_export_attempt_failures_total"}[$__interval]))
        '')
        (bars "Agent runs by provider and outcome" "short" "{{provider}} {{outcome}}" ''
          sum by (provider,outcome) (increase_pure(t3_runs_total[$__interval]))
        '')
        (lines "Wait before a run starts, 95th percentile" "ms" "{{provider}}" ''
          histogram_quantile(0.95, sum by (provider,le) (increase_pure(t3_run_queue_wait_bucket[1h])))
        '')
        (lines "Agent process memory" "bytes" "{{host.name}} {{group}}" ''
          max by ("host.name",group) (t3_process_group_resident_bytes)
        '')
        (lines "Memory by service" "bytes" "{{host.name}} {{service.name}}" ''
          max by ("host.name","service.name") ({"process.memory.usage"})
        '')
        measures.units
        (ranks "MCP response time, 95th percentile" "s"
          "{{service.name}} {{mcp.method.name}} {{gen_ai.tool.name}}"
          ''
            topk(10, histogram_quantile(0.95, sum by (le,"service.name","mcp.method.name","gen_ai.tool.name") (increase_pure({"mcp.server.operation.duration_bucket"}[$__range]))))
          ''
        )
        (bars "Failed MCP calls" "short" "{{service.name}} {{error.type}}" ''
          sum by ("service.name","error.type") (increase_pure({"mcp.server.operation.duration_count","error.type"!=""}[$__interval]))
        '')
        (records "Errors of services, units and Nx tasks" ''
          severity_number:>=17 | fields _time, _msg, severity_text, host.name, service.name, trace_id, span_id
        '')
      ];
    };
  };
in
{

  _module.args = { inherit telemetry; };

  local.secrets.refs.${ingressToken} = { };

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.opentelemetry-collector-contrib =
    { lib, pkgs, ... }:
    {
      package = lib.mkDefault pkgs.local.opentelemetry-collector-contrib;
      flags."--config" = "file:${
        (pkgs.formats.yaml { }).generate "otelcol-sandbox.yaml" sandboxCollector
      }";
    };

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
      let
        inherit (config.local) host user;
      in
      {
        local.listeners = collectorListener;
        services.opentelemetry-collector = {
          enable = true;
          package = pkgs.local.opentelemetry-collector-contrib;
          settings = lib.mkMerge [
            (hostCollector config.local)
            linuxCollector
            (lib.mkIf host.homeManager (runRecords config.home-manager.users.${user.username}.xdg.stateHome))
          ];
        };
        systemd.services.opentelemetry-collector.serviceConfig.AmbientCapabilities =
          lib.mkIf host.homeManager
            [
              "CAP_DAC_READ_SEARCH"
            ];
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

            onepassword-secrets.secrets.${secretName ingressToken} = {
              reference = refs.${ingressToken}.ref;
              services = [ "opentelemetry-collector" ];
            };
            opentelemetry-collector.settings = {
              extensions.bearertokenauth.filename = "\${env:CREDENTIALS_DIRECTORY}/${ingress}";
              receivers."otlp/${ingress}".protocols.http = {
                endpoint = socket config.local ingress;
                auth.authenticator = "bearertokenauth";
              };
              service = {
                extensions = [ "bearertokenauth" ];
                pipelines = lib.mapAttrs' (signal: lib.nameValuePair "${signal}/${ingress}") (
                  pipelines (from "otlp/${ingress}") [ ] sinks
                );
              };
            };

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
                alerting.rules.settings.groups = [
                  {
                    orgId = 1;
                    name = views.Compute.title;
                    folder = "Compute";
                    interval = "5m";
                    rules = alerts;
                  }
                ];
              };
            };

          }
        ];

        systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkBefore [
          (lib.getExe ensureGrafanaKey)
        ];
        systemd.services.opentelemetry-collector = {
          after = map (name: "${name}.service") stores;
          serviceConfig.LoadCredential = [
            "${ingress}:${config.services.onepassword-secrets.secretPaths.${secretName ingressToken}}"
          ];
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
        log = "/var/log/otelcol.log";
        host = hostCollector config.local;
        runs = runRecords config.home-manager.users.${config.local.user.username}.xdg.stateHome;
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
          service.pipelines.logs.receivers =
            host.service.pipelines.logs.receivers
            ++ runs.service.pipelines.logs.receivers
            ++ [ "file_log/uploads" ];
        };
        settings = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (
          lib.foldl' lib.recursiveUpdate host [
            runs
            uploads
          ]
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
