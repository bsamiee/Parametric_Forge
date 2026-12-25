{
  config,
  lib,
  self,
  webPorts,
  ...
}:
let
  inherit (config.local) theme;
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

  # --- [HOST_COLLECTOR] -----------------------------------------------------------------

  collectorListener.opentelemetry-collector = [ { port = 14318; } ];
  ingress = "otlp";
  notice = "alert";
  ignoredServices = "^(buildx|core:.*)$";
  readMetrics =
    lib.concatMap (view: lib.concatMap (panel: panel.targets) view.panels) (lib.attrValues views)
    ++ lib.concatMap (rule: lib.catAttrs "model" rule.data) alerts
    |> lib.catAttrs "expr"
    |> lib.concatLines;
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
        inherit receivers processors;
        exporters = [ sinks.${signal} ];
      }
    );
  derive = lib.mapAttrsToList (
    name: expression: {
      type = "add";
      field = ''attributes["${name}"]'';
      value = "EXPR(${expression})";
    }
  );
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
          metric_conditions = [ "Index(${builtins.toJSON readMetrics}, metric.name) < 0" ];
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
        pipelines =
          pipelines
            [
              "filter"
              "resource"
            ]
            {
              logs = [ "otlp" ];
              metrics = [
                "file_stats"
                "host_metrics"
                "otlp"
              ];
              traces = [ "otlp" ];
            };
      };
    };

  # --- [RUN_RECORDS] --------------------------------------------------------------------

  runs = "boatparty.runs";
  removals = "boatparty.removals";
  starts = {
    "boatparty.starts.used" = "starts_day_used";
    "boatparty.starts.limit" = "starts_day_limit";
  };
  runFields = {
    duration = ''["seconds"]'';
    preparation = ''["prep_seconds"]'';
    wait = ''["waited_seconds"]'';
    connect = ''["connect_seconds"]'';
    snapshot = ''["snapshot_seconds"]'';
    transfer = ''["transfer_seconds"]'';
    apply = ''["apply_seconds"]'';
    steps = ''["steps_seconds"]'';
    launch = ''["launch_seconds"]'';
    boot = ''["start_seconds"]'';
    prepare = ''["prepare_seconds"]'';
    steal = ''["cpu_steal_percent"]'';
    sync = ''["pack_bytes"]'';
    kills = ''["resources"]["oom_kills_since_last_run"]'';
    repeats = ''["repeats"]'';
    speed = ''["thread_mib_per_second"]'';
  };
  measured = lib.mapAttrs (measure: _: "boatparty.run.${measure}") runFields;
  bounds = [
    0
  ]
  ++ lib.concatMap (
    power:
    map (part: part * lib.foldl' (bound: _: 2 * bound) 0.125 (lib.range 1 power)) [
      1
      1.25
      1.5
      1.75
    ]
  ) (lib.range 0 37);
  runRecords = stateHome: {
    receivers."file_log/runs" = {
      include = [ "${stateHome}/boatparty/runs.jsonl" ];
      storage = "file_storage";
      operators = [
        { type = "json_parser"; }
      ]
      ++ derive {
        start = ''attributes["kind"] == "supply" ? (attributes["started_member"] == true ? "created" : "none") : attributes["kind"] == "local" ? "local" : attributes["started_member"] == true ? "waited" : "running"'';
        served = ''(attributes["commands"] ?? 0) > 0 ? "commands" : "none"'';
        outcome = ''attributes["error"] != nil ? "engine failed" : attributes["kind"] == "supply" ? "success" : attributes["failed_step"] != nil ? "step failed" : attributes["cancelled"] == true or attributes["exit_code"] == nil ? "cancelled" : attributes["exit_code"] == 0 ? "success" : "failure"'';
      };
    };
    connectors."signal_to_metrics/runs".logs = [
      {
        name = runs;
        attributes =
          map
            (key: {
              inherit key;
              optional = true;
            })
            [
              "start"
              "outcome"
              "acquired"
              "project"
              "paid_start"
              "slow_machine"
            ];
        conditions = [ ''log.attributes["kind"] != "removal"'' ];
        sum.value = "1";
      }
      {
        name = removals;
        attributes = map (key: { inherit key; }) [
          "reason"
          "served"
        ];
        conditions = [ ''log.attributes["kind"] == "removal"'' ];
        sum.value = "1";
      }
    ]
    ++ lib.mapAttrsToList (name: field: {
      inherit name;
      conditions = [ ''log.attributes["${field}"] != nil'' ];
      gauge.value = ''Double(log.attributes["${field}"])'';
    }) starts
    ++ lib.mapAttrsToList (measure: field: {
      name = measured.${measure};
      attributes = [
        { key = "start"; }
        {
          key = "slow_machine";
          optional = true;
        }
      ];
      conditions = [ "log.attributes${field} != nil" ];
      histogram = {
        value = "Double(log.attributes${field})";
        buckets = bounds;
      };
    }) runFields;
    service.pipelines = {
      "logs/runs" = {
        receivers = [ "file_log/runs" ];
        exporters = [ "signal_to_metrics/runs" ];
      };
    }
    // lib.mapAttrs' (signal: lib.nameValuePair "${signal}/runs") (
      pipelines [
        "filter"
        "resource"
      ] { metrics = [ "signal_to_metrics/runs" ]; }
    );
  };

  # --- [NIX_COUNTS] ---------------------------------------------------------------------

  nixCounts =
    pkgs:
    pkgs.writeShellApplication {
      name = "nix-counts";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
        pkgs.sqlite
      ];
      text = ''
        now=$(date +%s)
        since=$(date -r "$1" +%s 2>/dev/null || echo $((now - 300)))
        window="between $since and $((now - 1))"
        {
          printf '%s\0' ~root/.cache/nix/binary-cache-v[0-9]*.sqlite | xargs -0 -I{} sqlite3 -readonly -json {} \
            "select 'nix.cache.lookups' name, c.url [nix.cache.url], iif(n.present, 'hit', 'miss') [nix.cache.outcome], count(*) value
              from NARs n join BinaryCaches c on c.id = n.cache where n.timestamp $window group by 2, 3"
          sqlite3 -readonly -json /nix/var/nix/db/db.sqlite \
            "select 'nix.store.paths' name, iif(ifnull(ultimate, 0), 'built', 'substituted') [nix.store.path.source],
                iif(ifnull(ultimate, 0), ''', substr(sigs, 1, instr(sigs, ':') - 1)) [nix.cache.key], count(*) value
              from ValidPaths where registrationTime $window and path not like '%.drv' and (ifnull(ultimate, 0) or ifnull(sigs, ''') != ''') group by 2, 3"
        } | jq --slurp --compact-output --arg since "$since" --arg now "$now" '
          add // [] | group_by(.name) | map({
            name: .[0].name,
            sum: {
              aggregationTemporality: 1,
              isMonotonic: true,
              dataPoints: map({
                asInt: (.value | tostring),
                startTimeUnixNano: ($since + "000000000"),
                timeUnixNano: ($now + "000000000"),
                attributes: (del(.name, .value) | to_entries | map({key, value: {stringValue: .value}}))
              })
            }
          }) | {resourceMetrics: [{resource: {attributes: [{key: "service.name", value: {stringValue: "nix"}}]}, scopeMetrics: [{metrics: .}]}]}' |
          curl --fail --silent --show-error --header 'content-type: application/json' --data-binary @- "$2/v1/metrics" >/dev/null
        touch --date "@$now" "$1"
      '';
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
        exclude = [
          "/sys/fs/cgroup/**/user@*.service/cpu.stat"
          "/sys/fs/cgroup/**/*.scope/**/cpu.stat"
        ];
        include_file_path = true;
        operators =
          map (operator: operator // { "if" = ''attributes["log.file.name"] == "cpu.stat"''; })
            (derive {
              "systemd.unit.name" = ''split(attributes["log.file.path"], "/")[-2]'';
              "cpu.mode" = ''split(body, "_")[0]'';
            });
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
    watched = shapes.ranks // {
      fieldConfig.defaults = {
        max = 1;
        color.mode = "thresholds";
        thresholds = {
          mode = "absolute";
          steps = [
            {
              color = "green";
              value = null;
            }
            {
              color = "red";
              value = 1;
            }
          ];
        };
      };
    };
    records = {
      type = "logs";
      options = {
        enableLogDetails = true;
        showTime = true;
      };
    };
    recorded = lib.recursiveUpdate shapes.lines {
      fieldConfig.overrides = [
        {
          matcher = {
            id = "byRegexp";
            options = "/ ${unstated}$/";
          };
          properties = [
            {
              id = "unit";
              value = "short";
            }
            {
              id = "custom.axisPlacement";
              value = "right";
            }
          ];
        }
      ];
    };
  };
  lines = panel "metrics" { } shapes.lines;
  bars = panel "metrics" { } shapes.bars;
  ranks = panel "metrics" { instant = true; } shapes.ranks;
  logBars = panel "logs" { queryType = "statsRange"; } shapes.bars;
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
  unstated = "records without a value";
  sandboxed = ''start=~"running|waited"'';
  hourly = selector: "sum(sum_over_time({${selector}}[1h]))";
  spread =
    measure: selector: range:
    ''sum by (le) (sum_over_time({"${measured.${measure}}_bucket"${selector}}${range}))'';
  quantile = phi: buckets: "histogram_quantile(${phi}, ${buckets})";
  typical = {
    median = quantile "0.5";
    "95th percentile" = quantile "0.95";
  };
  distributed = lib.mapAttrs (
    measure: figures: {
      valued = ''"${measured.${measure}}_count",${sandboxed}'';
      figures = lib.mapAttrs (_: figure: figure (spread measure ",${sandboxed}" "[1h]")) figures;
    }
  );
  recorded =
    title: unit: subjects:
    panel "metrics" { } shapes.recorded title unit "{{figure}}" ''
      (
        ${lib.concatStringsSep ",\n" (
          lib.concatLists (
            lib.mapAttrsToList (
              subject:
              { valued, figures }:
              lib.mapAttrsToList (figure: expr: ''label_set(${expr}, "figure", "${subject} ${figure}")'') (
                figures
                // {
                  ${unstated} =
                    let
                      sent = hourly ''"${runs}",${sandboxed}'';
                    in
                    "${sent} - (${hourly valued} or 0 * ${sent})";
                }
              )
            ) subjects
          )
        )}
      )
    '';
  unusual =
    measure: selector: today: before:
    "${quantile today (spread measure selector "[1d]")} > ${
      quantile before (spread measure selector "[7d] offset 1d")
    }";
  alert = signal: query: title: expr: {
    inherit title;
    uid = builtins.hashString "md5" title;
    condition = "C";
    noDataState = "OK";
    data = [
      {
        refId = "A";
        datasourceUid = datasources.${signal}.uid;
        relativeTimeRange = {
          from = 3600;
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
  metricAlert = alert "metrics" { instant = true; };
  routing = lib.filter (host: host.sandboxes != null) (lib.attrValues config.local.hosts);
  holder = lib.findSingle (host: lib.elem "compiler-cache" host.aspects) null null (
    lib.attrValues config.local.hosts
  );
  free = ''{"system.filesystem.usage",state="free",mountpoint="/","host.name"="${holder.name}"}'';
  watched = {
    "A command waited as long as its machine lets a command wait for a sandbox" = "(${
      lib.concatMapStringsSep ", " (
        host:
        let
          selector = ''"host.name"="${host.name}",${sandboxed}'';
          limit = lib.last (
            lib.filter (bound: bound <= host.sandboxes.account.defaults.acquire_wait_seconds) bounds
          );
        in
        ''label_set((1 - histogram_share(${toString limit}, sum by (le) (sum_over_time({"${measured.wait}_bucket",${selector}}[10m])))) * sum(sum_over_time({"${measured.wait}_count",${selector}}[10m])), "host.name", "${host.name}")''
      ) routing
    })";
    "The helper passed with nothing to start more often than commands ran" = ''
      sum by ("host.name") (sum_over_time({"${runs}",start="none",outcome="success"}[10m])) / sum by ("host.name") (sum_over_time({"${runs}",${sandboxed}}[10m]))
    '';
    "Boat's starts of the day run out within the hour at the last hour's rate" = ''
      3600 * max(deriv({"boatparty.starts.used"}[1h])) / (max(last_over_time({"boatparty.starts.limit"}[1h])) - max(last_over_time({"boatparty.starts.used"}[1h])))
    '';
    "A sandbox's disk is 95% full" = ''
      max by ("boat.sandbox.name") ({"boat.sandbox.filesystem.utilization"}) / 0.95
    '';
    "A sandbox start failed" = ''
      sum by ("host.name") (sum_over_time({"${runs}",start=~"created|none",outcome="engine failed"}[10m]))
    '';
    "A host ran ten minutes with under one thread idle" = ''
      sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"}[10m])) / (sum by ("host.name") (rate({"system.cpu.time"}[10m])) - 1)
    '';
    "The store host's disk is full within a day at the last hour's rate, growth of the cache server aside" =
      ''
        max by ("host.name",device) (86400 * (-deriv(${free}[1h]) - on ("host.name") group_left () max by ("host.name") (deriv({"cache.disk.usage"}[1h]))) / ${free})
      '';
  };
  alerts =
    lib.mapAttrsToList (
      title: near: metricAlert title "(${near}) >= 1" // { notification_settings.receiver = notice; }
    ) watched
    ++ [
      (
        metricAlert "A sandbox ran an hour with nothing to do" ''
          {"boat.sandbox.cpu.utilization"} < 0.05
        ''
        // {
          for = "1h";
        }
      )
      (alert "logs" { queryType = "stats"; } "Boat reports a sandbox in error or out of reach" ''
        service.name:=boat event.name:in(sandbox.error,sandbox.degraded) | stats by (boat.sandbox.name,event.name) count_uniq(boat.event.id) events
      '')
      (metricAlert "A step or the engine failed a command, or a run ended with processes killed for memory" ''
        (
          sum by ("host.name",project,outcome) (sum_over_time({"${runs}",${sandboxed},outcome=~"step failed|engine failed"}[1h])),
          label_set(${hourly ''"${measured.kills}_sum"''}, "outcome", "killed for memory")
        ) > 0
      '')
      (metricAlert "Sandbox starts today take longer than 19 in 20 of the week before" (
        unusual "preparation" '',start="waited"'' "0.5" "0.95"
      ))
      (metricAlert
        "Other machines take more CPU from sandbox runs today than in 19 of 20 runs of the week before"
        (unusual "steal" "" "0.5" "0.95")
      )
      (metricAlert "A sync today is larger than every sync of the week before" (
        unusual "sync" "" "1" "1"
      ))
      (metricAlert "A machine or the sandboxes read a compiler cache level they never write and find nothing in" ''
        sum by ("host.name","compiler.cache.level") (increase({"compiler.cache.level.requests","compiler.cache.outcome"="miss"}[1d])) > 0
          unless sum by ("host.name","compiler.cache.level") (increase({"compiler.cache.level.requests","compiler.cache.outcome"=~"hit|write"}[1d])) > 0
          and on ("host.name","compiler.cache.level") group by ("host.name","compiler.cache.level") ({"compiler.cache.level.requests","compiler.cache.outcome"="write"})
      '')
      (metricAlert "The store host's free disk space is under the level at which its Nix daemon collects garbage" ''
        min by ("host.name") (${free}) < ${
          toString self.nixosConfigurations.${holder.name}.config.nix.settings.min-free
        }
      '')
    ];
  views = {
    Compute = {
      title = "Hosts against sandboxes";
      panels = [
        (panel "metrics" { instant = true; } shapes.watched
          "Each watched figure as a share of the level that alerts"
          "percentunit"
          "{{figure}} {{host.name}} {{boat.sandbox.name}}"
          ''
            (
              ${lib.concatStringsSep ",\n" (
                lib.mapAttrsToList (title: near: ''label_set(${near}, "figure", "${title}")'') watched
              )}
            )
          ''
        )
        (lines "Hours of sandbox machines, of commands in them and of preparation before commands, by hour"
          "h"
          "{{figure}}"
          ''
            (
              label_set(sum_over_time(max({"boat.account.sandboxes.active"})[1h:1m]) / 60, "figure", "machines running on the account"),
              label_set(${hourly ''"${measured.duration}_sum",${sandboxed}''} / 3600, "figure", "commands"),
              label_set(${hourly ''"${measured.preparation}_sum",${sandboxed}''} / 3600, "figure", "preparation")
            )
          ''
        )
        (lines "Load per logical CPU" "short" "{{host.name}}" ''
          max by ("host.name") ({"system.cpu.load_average.1m"})
        '')
        (lines "Time work stalled for CPU, memory or I/O on Linux" "percentunit"
          "{{host.name}} {{resource}}"
          ''
            max by ("host.name",resource) (label_replace(rate({__name__=~"${lib.concatStringsSep "|" pressureNames}"}) keep_metric_names, "resource", "$1 $2", "__name__", "system.(.+).linux.pressure.(.+)_time"))
          ''
        )
        (lines "CPU in use" "percentunit" "{{host.name}}" ''
          sum by ("host.name") (rate({"system.cpu.time",state!~"idle|wait"})) / sum by ("host.name") (rate({"system.cpu.time"}))
        '')
        (lines "CPU cores in use by systemd unit, or by program where it reports itself" "short"
          "{{host.name}} {{unit}}"
          ''
            topk_max(10, sum by ("host.name",unit) (label_replace(rate({"systemd.service.cpu.time"}) / 1e6, "unit", "$1", "systemd.unit.name", "(.+)[.](?:service|slice)")
              or label_replace(rate({"process.cpu.time"}), "unit", "$1", "service.name", "(.+)")))
          ''
        )
        (lines "Sandboxes running, and CPU in use counted in whole sandboxes, by project" "short"
          "{{boat.sandbox.label.boatparty.project}} {{state}}"
          ''
            (
              label_set(count by ("boat.sandbox.label.boatparty.project") ({"boat.sandbox.cpu.utilization"}), "state", "running"),
              label_set(sum by ("boat.sandbox.label.boatparty.project") ({"boat.sandbox.cpu.utilization"}), "state", "busy"),
              label_set(max({"boat.account.sandboxes.active"}), "state", "running on the account"),
              label_set(max({"boat.account.sandboxes.limit"}), "state", "limit of the plan")
            )
          ''
        )
        (lines "Fullest memory and disk, and most time stalled on disk I/O, among sandboxes of each project"
          "percentunit"
          "{{boat.sandbox.label.boatparty.project}} {{__name__}}"
          ''
            max by ("boat.sandbox.label.boatparty.project",__name__) ({__name__=~"boat.sandbox.memory.utilization|boat.sandbox.filesystem.utilization|boat.sandbox.io.pressure"})
          ''
        )
        (lines "Boat machine time left" "s" "included and bought" ''
          {"boat.account.credit.balance"}
        '')
        (logBars "Sandbox events" "short" "{{event.name}}" ''
          service.name:=boat event.name:* | stats by (event.name) count_uniq(boat.event.id) events
        '')
        (lines "Sandbox starts per 100 routed commands, by hour" "short" "{{host.name}} {{start}}" ''
          100 * sum by ("host.name",start) (sum_over_time({"${runs}",start="created"}[1h]))
            / on ("host.name") group_left () sum by ("host.name") (sum_over_time({"${runs}",${sandboxed}}[1h]))
        '')
        (lines "Linked commands a host ran itself and commands it sent to a sandbox, by hour" "short"
          "{{host.name}} {{start}}"
          ''
            sum by ("host.name",start) (sum_over_time({"${runs}",start=~"local|running|waited"}[1h]))
          ''
        )
        (recorded "Seconds of a sandbox run, before its command and in each phase before it, by hour" "s" (
          distributed (
            lib.genAttrs
              [
                "duration"
                "preparation"
                "wait"
                "connect"
                "snapshot"
                "transfer"
                "apply"
                "steps"
                "launch"
              ]
              (_: {
                inherit (typical) median;
              })
          )
        ))
        (bars "Sandboxes the engine removed, by reason and whether one ran a command" "short"
          "{{reason}}, ran {{served}}"
          ''
            sum by (reason,served) (sum_over_time({"${removals}"}[$__interval]))
          ''
        )
        (lines "Boat starts used in the last day, and the plan's limit" "short" "{{__name__}}" ''
          max by (__name__) (last_over_time({__name__=~"${lib.concatStringsSep "|" (lib.attrNames starts)}"}[1h]))
        '')
        (lines "Seconds of a sandbox start, of its boot and of its preparation, median by hour" "s"
          "{{figure}}"
          ''
            (
              ${lib.concatStringsSep ",\n" (
                lib.mapAttrsToList
                  (
                    figure: measure:
                    ''label_set(${typical.median (spread measure '',start="created"'' "[1h]")}, "figure", "${figure}")''
                  )
                  {
                    "whole start" = "duration";
                    boot = "boot";
                    preparation = "prepare";
                  }
              )}
            )
          ''
        )
        (recorded "CPU other machines took from sandbox runs, by hour" "percent" (distributed {
          steal = typical;
        }))
        (recorded "Bytes sent to a sandbox before its command, by hour" "bytes" (distributed {
          sync = typical;
        }))
        (recorded "Commands that repeat an earlier one on an unchanged tree, by hour" "percentunit"
          (distributed {
            repeats."share of commands" = buckets: "1 - histogram_share(0, ${buckets})";
          })
        )
        (recorded "First commands of a checkout that a ready spare served, by hour" "percentunit" {
          acquired = {
            valued = ''"${runs}",acquired!=""'';
            figures."by a spare" =
              "${hourly ''"${runs}",acquired="spare"''} / ${hourly ''"${runs}",acquired!~"|own"''}";
          };
        })
        (recorded "Sandbox starts billed past the count the plan includes, by hour" "short" {
          starts = {
            valued = ''"${runs}",paid_start!=""'';
            figures.billed = hourly ''"${runs}",paid_start="true"'';
          };
        })
        (recorded "Sandbox runs on a machine slower than the engine's floor, by hour" "percentunit" {
          machines = {
            valued = ''"${runs}",slow_machine!=""'';
            figures."below the floor" =
              "${hourly ''"${runs}",slow_machine="true"''} / ${hourly ''"${runs}",slow_machine!=""''}";
          };
        })
        (lines "Seconds a sandbox command ran on each side of the engine's floor, median by hour" "s"
          "{{slow_machine}}"
          ''
            label_map(${typical.median ''sum by (le,slow_machine) (sum_over_time({"${measured.duration}_bucket",slow_machine!=""}[1h]))''}, "slow_machine", "true", "below the floor", "false", "at or above the floor")
          ''
        )
        (recorded "Megabytes a sandbox machine hashes each second on one thread, by hour" "MiBs"
          (distributed {
            speed = {
              inherit (typical) median;
              "5th percentile" = quantile "0.05";
            };
          })
        )
      ];
    };
    Build = {
      title = "Nx and caches";
      panels = [
        (bars "Tasks by outcome" "short" "{{nx.task.outcome}}" ''
          sum by ("nx.task.outcome") (sum_over_time({"nx.tasks"}[$__interval]))
        '')
        (lines "Lookups each cache answers, by hour" "percentunit" "{{host.name}} {{cache}}" ''
          WITH (
            tasks(outcomes) = sum_over_time({"nx.tasks","nx.task.outcome"=~outcomes}[1h]),
            compiles(outcomes) = increase({"compiler.cache.requests","compiler.cache.outcome"=~outcomes}[1h]),
            lints(levels, outcomes) = increase({"compiler.cache.level.requests","compiler.cache.tool"="clang-tidy-cache","compiler.cache.level"=~levels,"compiler.cache.outcome"=~outcomes}[1h]),
            share(cache, hits, lookups) = label_set(sum by ("host.name") (hits or 0 * lookups) / sum by ("host.name") (lookups), "cache", cache)
          )
          (
            share("Nx on this host", tasks("local.*"), tasks("local.*|remote.*|miss")),
            share("Nx remote", tasks("remote.*"), tasks("remote.*|miss")),
            share("compiler", compiles("hit"), compiles("hit|miss")),
            share("clang-tidy", lints(".*", "hit"), lints("local", "hit|miss"))
          )
        '')
        (lines "Results another machine computed, by hour" "short" "{{host.name}} {{cache}}" ''
          (
            label_set(sum by ("host.name") (sum_over_time({"nx.tasks","nx.task.outcome"="remote_hit"}[1h])), "cache", "Nx remote"),
            label_move(sum by ("host.name","compiler.cache.level") (increase({"compiler.cache.level.requests","compiler.cache.outcome"="hit"}[1h])), "compiler.cache.level", "cache")
          )
        '')
        (lines "Lookups each Nix cache answered, by hour" "percentunit" "{{host.name}} {{nix.cache.url}}" ''
          sum by ("host.name","nix.cache.url") (sum_over_time({"nix.cache.lookups","nix.cache.outcome"="hit"}[1h]) or 0 * sum_over_time({"nix.cache.lookups"}[1h]))
            / sum by ("host.name","nix.cache.url") (sum_over_time({"nix.cache.lookups"}[1h]))
        '')
        (bars "Store paths a host built, and paths it took from each cache" "short"
          "{{host.name}} {{nix.store.path.source}} {{nix.cache.key}}"
          ''
            sum by ("host.name","nix.store.path.source","nix.cache.key") (sum_over_time({"nix.store.paths"}[$__interval]))
          ''
        )
        (lines "Lookups each store on Derby answered, by hour" "percentunit" "{{cache.store}}" ''
          sum by ("cache.store") (increase_pure({"cache.requests","cache.operation"="get","cache.outcome"="hit"}[1h]) or 0 * increase_pure({"cache.requests","cache.operation"="get"}[1h]))
            / sum by ("cache.store") (increase_pure({"cache.requests","cache.operation"="get","cache.outcome"=~"hit|miss"}[1h]))
        '')
        (spanLines "Nx run time, 95th percentile" "s" "{{host}}" ''
          "span_attr:nx.run.outcome":* | stats by ("resource_attr:host.name") quantile(0.95, duration) p95
            | math p95 / 1e9 as seconds | delete p95 | rename "resource_attr:host.name" as host
        '')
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
        (ranks "Compiler cache misses, refusals and errors" "short"
          "{{compiler.cache.outcome}} {{compiler.cache.subject}}"
          ''
            topk(10, sum by ("compiler.cache.outcome","compiler.cache.subject") (increase({"compiler.cache.requests","compiler.cache.outcome"!="hit"}[$__range])))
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
        (bars "Requests to each store on Derby" "short" cacheLegend ''
          sum by ("cache.store","cache.operation","cache.outcome") (increase_pure({"cache.requests"}[$__interval]))
        '')
        (bars "Bytes each store on Derby read and wrote" "bytes" cacheLegend ''
          sum by ("cache.store","cache.operation","cache.outcome") (increase_pure({"cache.io"}[$__interval])) > 0
        '')
        (lines "Response time of Derby's stores through the last byte, and to the first, 95th percentile"
          "s"
          cacheLegend
          ''
            (histogram_quantile(0.95, sum by (le,"cache.store","cache.operation","cache.outcome") (increase_pure({"http.server.request.duration_bucket","service.name"="nx-cache"}[1h]))),
              label_set(histogram_quantile(0.95, sum by (le) (increase_pure({"cache.first_byte.duration_bucket"}[1h]))), "cache.operation", "get", "cache.outcome", "first byte"))
          ''
        )
        (lines "Disk the stores on Derby use, of what they may take" "percentunit" "{{host.name}}" ''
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
        (spanLines "Wait from a thread's launch to its agent" "s" "{{host}} {{__name__}}" ''
          name:="ThreadLaunchService.prepareInBackground" | stats by ("resource_attr:host.name") quantile(0.5, duration) p50, quantile(0.9, duration) p90
            | math p50 / 1e9 as median, p90 / 1e9 as "90th percentile" | delete p50, p90 | rename "resource_attr:host.name" as host
        '')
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

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.sandboxVariables = _: {
    OTEL_EXPORTER_OTLP_ENDPOINT = config.local.network.services.${ingress}.url;
    OTEL_EXPORTER_OTLP_TIMEOUT = "2000";
    OTEL_RESOURCE_ATTRIBUTES = "host.name=boat,boat.sandbox.name=$BOATPARTY_MEMBER";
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
        systemd.services.nix-counts = {
          startAt = "*:0/5";
          serviceConfig = {
            Type = "oneshot";
            StateDirectory = "nix-counts";
            ExecStart = "${lib.getExe (nixCounts pkgs)} %S/nix-counts/read ${(telemetry config.local).OTEL_EXPORTER_OTLP_ENDPOINT}";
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
        inherit (config.local) host;
        inherit (config.local.site.network.tailnet) services;
        inherit (config.services) webhook;
        urls = origins config.local;
        notify = pkgs.writeShellApplication {
          name = "notify";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.curl
            pkgs.openssl
            pkgs.xxd
          ];
          bashOptions = [ ];
          excludeShellChecks = [ "SC1091" ];
          text = ''
            source ${config.services.onepassword-secrets.secretPaths.shellfishRc}
            notify "$@"
          '';
        };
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
            ${notice} = [ { port = 9318; } ];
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

            # --- [WEBHOOK]

            onepassword-secrets.secrets.shellfishRc = {
              reference = refs.SHELLFISH_RC.ref;
              owner = webhook.user;
              services = [ "webhook" ];
            };
            webhook = {
              enable = true;
              ip = (lib.head config.local.listeners.${notice}).address;
              inherit (lib.head config.local.listeners.${notice}) port;
              hooks.${notice} = {
                execute-command = lib.getExe notify;
                include-command-output-in-response = true;
                pass-arguments-to-command =
                  map
                    (name: {
                      source = "payload";
                      inherit name;
                    })
                    [
                      "title"
                      "message"
                    ];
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
                alerting = {
                  rules.settings.groups = [
                    {
                      orgId = 1;
                      name = views.Compute.title;
                      folder = "Compute";
                      interval = "1m";
                      rules = alerts;
                    }
                  ];
                  contactPoints.settings.contactPoints = [
                    {
                      name = notice;
                      receivers = [
                        {
                          uid = notice;
                          type = "webhook";
                          disableResolveMessage = true;
                          settings = {
                            url = "http://${socket config.local notice}/${webhook.urlPrefix}/${notice}";
                            title = "{{ .CommonLabels.alertname }}";
                            message = ''
                              {{ range .Alerts.Firing }}{{ (.Labels.Remove (stringSlice "alertname" "grafana_folder")).Values | join " " }}
                              {{ end }}'';
                          };
                        }
                      ];
                    }
                  ];
                };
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
        host = hostCollector config.local;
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
        settings = (pkgs.formats.yaml { }).generate "otelcol-host.yaml" (
          lib.foldl' lib.recursiveUpdate host [
            (runRecords config.home-manager.users.${config.local.user.username}.xdg.stateHome)
            uploads
          ]
        );
      in
      {
        local.listeners = collectorListener;
        launchd.daemons.nix-counts = {
          command = "${lib.getExe (nixCounts pkgs)} /var/db/nix-counts ${(telemetry config.local).OTEL_EXPORTER_OTLP_ENDPOINT}";
          serviceConfig.StartInterval = 300;
        };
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
