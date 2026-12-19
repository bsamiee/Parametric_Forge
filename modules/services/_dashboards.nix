{
  lib,
  pkgs,
  theme,
}:
let
  inherit (theme) roles;
  json = pkgs.formats.json { };

  # --- [DATASOURCES] --------------------------------------------------------------------

  ds = {
    metrics = {
      type = "victoriametrics-metrics-datasource";
      uid = "victoriametrics";
    };
    logs = {
      type = "victoriametrics-logs-datasource";
      uid = "victorialogs";
    };
  };

  # --- [COLORS_AND_THRESHOLDS] ----------------------------------------------------------

  color = {
    success = roles.state.success.hex;
    warning = roles.state.warning.hex;
    attention = roles.state.attention.hex;
    danger = roles.state.danger.hex;
    info = roles.state.info.hex;
    primary = roles.accent.primary.hex;
    secondary = roles.accent.secondary.hex;
    structural = roles.accent.structural.hex;
    muted = roles.text.subtle.hex;
  };

  mkThresholds = steps: {
    mode = "absolute";
    steps = map (step: {
      value = lib.elemAt step 0;
      color = lib.elemAt step 1;
    }) steps;
  };

  thresholds = {
    hitRate = mkThresholds [
      [
        null
        color.danger
      ]
      [
        0.5
        color.warning
      ]
      [
        0.8
        color.success
      ]
    ];
    utilization = mkThresholds [
      [
        null
        color.success
      ]
      [
        0.7
        color.warning
      ]
      [
        0.85
        color.danger
      ]
    ];
    latencySeconds = mkThresholds [
      [
        null
        color.success
      ]
      [
        0.25
        color.warning
      ]
      [
        1.0
        color.danger
      ]
    ];
    errorCount = mkThresholds [
      [
        null
        color.success
      ]
      [
        1
        color.danger
      ]
    ];
    accent =
      hex:
      mkThresholds [
        [
          null
          hex
        ]
      ];
  };

  # --- [TARGETS_AND_VARIABLES] ----------------------------------------------------------

  refIds = [
    "A"
    "B"
    "C"
    "D"
    "E"
    "F"
    "G"
    "H"
  ];

  indexTargets = lib.imap0 (index: target: { refId = lib.elemAt refIds index; } // target);

  vmTarget =
    {
      expr,
      legendFormat ? "",
      instant ? false,
      exemplar ? false,
      format ? null,
    }:
    {
      datasource = ds.metrics;
      editorMode = "code";
      inherit expr legendFormat;
      range = !instant;
    }
    // lib.optionalAttrs instant { inherit instant; }
    // lib.optionalAttrs exemplar { inherit exemplar; }
    // lib.optionalAttrs (format != null) { inherit format; };

  vlTarget =
    {
      expr,
      maxLines ? 100,
      queryType ? "instant",
    }:
    {
      datasource = ds.logs;
      editorMode = "code";
      inherit expr maxLines queryType;
    };

  queryVar =
    {
      name,
      label,
      query,
      multi ? true,
      includeAll ? true,
    }:
    {
      inherit
        name
        label
        query
        multi
        includeAll
        ;
      type = "query";
      datasource = ds.metrics;
      refresh = 2;
      sort = 1;
      allValue = ".*";
      current = {
        selected = true;
        text = "All";
        value = "$__all";
      };
    };

  colorOverride = name: hex: {
    matcher = {
      id = "byName";
      options = name;
    };
    properties = [
      {
        id = "color";
        value = {
          fixedColor = hex;
          mode = "fixed";
        };
      }
    ];
  };

  # --- [PANEL_BUILDERS] -----------------------------------------------------------------

  fieldConfig =
    {
      unit,
      decimals ? null,
      min ? null,
      max ? null,
      noValue ? null,
      thresholds ? null,
      custom ? { },
      overrides ? [ ],
    }:
    {
      defaults = {
        inherit unit custom;
      }
      // lib.optionalAttrs (decimals != null) { inherit decimals; }
      // lib.optionalAttrs (min != null) { inherit min; }
      // lib.optionalAttrs (max != null) { inherit max; }
      // lib.optionalAttrs (noValue != null) { inherit noValue; }
      // lib.optionalAttrs (thresholds != null) { inherit thresholds; };
      inherit overrides;
    };

  stat =
    {
      title,
      description ? "",
      w ? null,
      unit,
      decimals ? null,
      targets,
      thresholds ? thresholds.accent color.primary,
      graphMode ? "area",
      calc ? "lastNotNull",
      noValue ? null,
    }:
    {
      inherit title description w;
      type = "stat";
      datasource = ds.metrics;
      targets = indexTargets targets;
      fieldConfig = fieldConfig {
        inherit
          unit
          decimals
          noValue
          thresholds
          ;
      };
      options = {
        inherit graphMode;
        colorMode = "value";
        justifyMode = "auto";
        textMode = "auto";
        orientation = "auto";
        reduceOptions = {
          calcs = [ calc ];
          fields = "";
          values = false;
        };
      };
    };

  gauge =
    {
      title,
      description ? "",
      w ? null,
      unit,
      min ? 0,
      max ? 1,
      decimals ? 1,
      targets,
      thresholds,
      noValue ? null,
    }:
    {
      inherit title description w;
      type = "gauge";
      datasource = ds.metrics;
      targets = indexTargets targets;
      fieldConfig = fieldConfig {
        inherit
          unit
          min
          max
          decimals
          noValue
          thresholds
          ;
      };
      options = {
        orientation = "auto";
        showThresholdLabels = false;
        showThresholdMarkers = true;
        reduceOptions = {
          calcs = [ "lastNotNull" ];
          fields = "";
          values = false;
        };
      };
    };

  barGauge =
    {
      title,
      description ? "",
      w ? null,
      unit,
      min ? 0,
      max ? 1,
      decimals ? 1,
      targets,
      thresholds,
      noValue ? null,
    }:
    {
      inherit title description w;
      type = "bargauge";
      datasource = ds.metrics;
      targets = indexTargets targets;
      fieldConfig = fieldConfig {
        inherit
          unit
          min
          max
          decimals
          noValue
          thresholds
          ;
      };
      options = {
        orientation = "horizontal";
        displayMode = "gradient";
        valueMode = "color";
        namePlacement = "auto";
        showUnfilled = true;
        reduceOptions = {
          calcs = [ "lastNotNull" ];
          fields = "";
          values = false;
        };
      };
    };

  timeSeries =
    {
      title,
      description ? "",
      w ? null,
      unit,
      min ? 0,
      max ? null,
      decimals ? null,
      targets,
      stacked ? false,
      fillOpacity ? (if stacked then 35 else 15),
      colors ? { },
      calcs ? [
        "lastNotNull"
        "mean"
        "max"
      ],
      noValue ? null,
    }:
    {
      inherit title description w;
      type = "timeseries";
      datasource = ds.metrics;
      targets = indexTargets targets;
      fieldConfig = fieldConfig {
        inherit
          unit
          min
          max
          decimals
          noValue
          ;
        custom = {
          drawStyle = "line";
          lineInterpolation = "smooth";
          lineWidth = 2;
          inherit fillOpacity;
          gradientMode = "opacity";
          showPoints = "never";
          spanNulls = true;
          stacking = {
            group = "A";
            mode =
              {
                true = "normal";
                false = "none";
              }
              .${lib.boolToString stacked};
          };
        };
        overrides = lib.mapAttrsToList colorOverride colors;
      };
      options = {
        legend = {
          displayMode = "table";
          placement = "bottom";
          showLegend = true;
          inherit calcs;
        };
        tooltip = {
          mode = "multi";
          sort = "desc";
        };
      };
    };

  logs =
    {
      title,
      description ? "",
      w ? null,
      targets,
    }:
    {
      inherit title description w;
      type = "logs";
      datasource = ds.logs;
      targets = indexTargets targets;
      options = {
        showTime = true;
        showLabels = true;
        showCommonLabels = false;
        wrapLogMessage = true;
        prettifyLogMessage = false;
        enableLogDetails = true;
        enableInfiniteScrolling = true;
        syntaxHighlighting = true;
        dedupStrategy = "none";
        sortOrder = "Descending";
      };
    };

  # --- [LAYOUT] -------------------------------------------------------------------------

  navLinks = [
    {
      title = "Nx Cache";
      url = "/d/nx-cache";
    }
    {
      title = "Hosts";
      url = "/d/hosts";
    }
    {
      title = "Nx Cache Service";
      url = "/d/nx-cache-service";
    }
  ];

  placeRow =
    y:
    {
      h,
      panels,
    }:
    let
      defaultW = 24 / lib.length panels;
      placed =
        lib.foldl'
          (
            acc: panel:
            let
              w = lib.defaultTo defaultW panel.w;
            in
            {
              x = acc.x + w;
              items = acc.items ++ [
                (
                  removeAttrs panel [ "w" ]
                  // {
                    gridPos = {
                      inherit (acc) x;
                      inherit y w h;
                    };
                  }
                )
              ];
            }
          )
          {
            x = 0;
            items = [ ];
          }
          panels;
    in
    {
      nextY = y + h;
      inherit (placed) items;
    };

  placeSections =
    sections:
    (lib.foldl'
      (
        acc: section:
        let
          header = {
            type = "row";
            inherit (section) title;
            collapsed = false;
            panels = [ ];
            gridPos = {
              x = 0;
              inherit (acc) y;
              w = 24;
              h = 1;
            };
          };
          laidOut =
            lib.foldl'
              (
                rowAcc: row:
                let
                  placed = placeRow rowAcc.y row;
                in
                {
                  y = placed.nextY;
                  items = rowAcc.items ++ placed.items;
                }
              )
              {
                y = acc.y + 1;
                items = [ ];
              }
              section.rows;
        in
        {
          inherit (laidOut) y;
          items = acc.items ++ [ header ] ++ laidOut.items;
        }
      )
      {
        y = 0;
        items = [ ];
      }
      sections
    ).items
    |> lib.imap1 (id: panel: panel // { inherit id; });

  mkDashboard =
    {
      uid,
      title,
      description,
      tags,
      refresh ? "15s",
      timeFrom ? "now-6h",
      variables ? [ ],
      sections,
    }:
    {
      inherit
        uid
        title
        description
        tags
        refresh
        ;
      schemaVersion = 42;
      version = 1;
      editable = false;
      preload = true;
      timezone = "browser";
      graphTooltip = 1;
      time = {
        from = timeFrom;
        to = "now";
      };
      links =
        navLinks
        |> lib.filter (item: item.url != "/d/${uid}")
        |> map (item: {
          inherit (item) title url;
          type = "link";
          keepTime = true;
          includeVars = false;
          targetBlank = false;
        });
      templating.list = variables;
      annotations.list = [ ];
      panels = placeSections sections;
    };

  # --- [NX_CACHE_DASHBOARD] -------------------------------------------------------------

  taskSelector = ''host_name=~"$host", nx_project=~"$project", nx_target=~"$target"'';

  nxCacheDashboard = mkDashboard {
    uid = "nx-cache";
    title = "Nx Cache & Build Overview";
    description = "Cache hit rates across local, remote NVMe, and R2 tiers, artifact throughput, latency, recent Nx runs, and fleet health.";
    tags = [
      "nx"
      "cache"
      "build"
      "home"
    ];
    variables = [
      (queryVar {
        name = "host";
        label = "Host";
        query = "label_values(nx_task_executions_total, host_name)";
      })
      (queryVar {
        name = "project";
        label = "Project";
        query = ''label_values(nx_task_executions_total{host_name=~"$host"}, nx_project)'';
      })
      (queryVar {
        name = "target";
        label = "Target";
        query = ''label_values(nx_task_executions_total{host_name=~"$host", nx_project=~"$project"}, nx_target)'';
      })
    ];
    sections = [
      {
        title = "Overview";
        rows = [
          {
            h = 5;
            panels = [
              (gauge {
                title = "Remote Cache Hit Rate";
                description = "NVMe + R2 hits divided by total GET requests on nx-cache.";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "0%";
                targets = [
                  (vmTarget {
                    expr = ''sum(increase(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit"}[$__range])) / clamp_min(sum(increase(cache_requests_total{service_name="nx-cache", cache_operation="get"}[$__range])), 1)'';
                    legendFormat = "Hit Rate";
                    instant = true;
                  })
                ];
              })
              (gauge {
                title = "Nx Task Hit Rate";
                description = "Local + remote task cache hits over all recorded delta Nx task executions.";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "Awaiting Nx runs";
                targets = [
                  (vmTarget {
                    expr = ''sum(sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status=~"local|remote"}[$__range])) / clamp_min(sum(sum_over_time(nx_task_executions_total{${taskSelector}}[$__range])), 1)'';
                    legendFormat = "Task Hit Rate";
                    instant = true;
                  })
                ];
              })
              (stat {
                title = "Bytes Served";
                description = "Total artifact bytes transmitted by nx-cache in the selected range.";
                unit = "bytes";
                decimals = 1;
                thresholds = thresholds.accent color.primary;
                noValue = "0 B";
                targets = [
                  (vmTarget {
                    expr = ''sum(increase(cache_io_bytes_total{service_name="nx-cache", network_io_direction="transmit"}[$__range]))'';
                    legendFormat = "Served";
                  })
                ];
              })
              (stat {
                title = "Bytes Stored";
                description = "Total artifact bytes received by nx-cache PUT requests.";
                unit = "bytes";
                decimals = 1;
                thresholds = thresholds.accent color.structural;
                noValue = "0 B";
                targets = [
                  (vmTarget {
                    expr = ''sum(increase(cache_io_bytes_total{service_name="nx-cache", network_io_direction="receive"}[$__range]))'';
                    legendFormat = "Stored";
                  })
                ];
              })
              (stat {
                title = "Disk Hit p95";
                description = "95th percentile GET latency served from Derby local NVMe.";
                unit = "s";
                decimals = 3;
                graphMode = "none";
                thresholds = thresholds.latencySeconds;
                noValue = "—";
                targets = [
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (increase(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="disk", cache_outcome="hit"}[$__range])))'';
                    legendFormat = "Disk p95";
                    instant = true;
                  })
                ];
              })
              (stat {
                title = "R2 Hit p95";
                description = "95th percentile GET latency served via Cloudflare R2 read-through.";
                unit = "s";
                decimals = 3;
                graphMode = "none";
                thresholds = thresholds.latencySeconds;
                noValue = "—";
                targets = [
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (increase(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="r2", cache_outcome="hit"}[$__range])))'';
                    legendFormat = "R2 p95";
                    instant = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Remote Cache Activity & Latency";
        rows = [
          {
            h = 8;
            panels = [
              (timeSeries {
                title = "Remote Cache Operations by Tier";
                description = "Disk hits, R2 read-through hits, puts, and misses per second.";
                unit = "reqps";
                stacked = true;
                colors = {
                  "Disk Hit" = color.success;
                  "R2 Hit" = color.primary;
                  "Put" = color.structural;
                  "Miss" = color.danger;
                };
                targets = [
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit", cache_tier="disk"}[$__rate_interval]))'';
                    legendFormat = "Disk Hit";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit", cache_tier="r2"}[$__rate_interval]))'';
                    legendFormat = "R2 Hit";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="put", cache_outcome="stored"}[$__rate_interval]))'';
                    legendFormat = "Put";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="miss"}[$__rate_interval]))'';
                    legendFormat = "Miss";
                  })
                ];
              })
              (timeSeries {
                title = "Artifact Bandwidth (Served vs Stored)";
                description = "Transfer rate across NVMe reads, R2 read-throughs, and artifact uploads.";
                unit = "Bps";
                colors = {
                  "Served (Disk)" = color.success;
                  "Served (R2)" = color.primary;
                  "Stored (Put)" = color.structural;
                };
                targets = [
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="transmit", cache_tier="disk"}[$__rate_interval]))'';
                    legendFormat = "Served (Disk)";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="transmit", cache_tier="r2"}[$__rate_interval]))'';
                    legendFormat = "Served (R2)";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="receive"}[$__rate_interval]))'';
                    legendFormat = "Stored (Put)";
                  })
                ];
              })
              (timeSeries {
                title = "Cache Request Latency (p50 / p95)";
                description = "HTTP request latency broken down by cache tier and write path.";
                unit = "s";
                colors = {
                  "Disk Hit p50" = color.success;
                  "Disk Hit p95" = color.primary;
                  "R2 Hit p95" = color.warning;
                  "Put p95" = color.secondary;
                };
                targets = [
                  (vmTarget {
                    expr = ''histogram_quantile(0.50, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="disk", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "Disk Hit p50";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="disk", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "Disk Hit p95";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="r2", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "R2 Hit p95";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", http_request_method="PUT"}[$__rate_interval])))'';
                    legendFormat = "Put p95";
                    exemplar = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Nx Task Cache (Local vs Remote vs Miss)";
        rows = [
          {
            h = 8;
            panels = [
              (timeSeries {
                title = "Nx Task Outcomes Over Time";
                description = "Delta counts of local cache hits, remote cache hits, and misses per interval.";
                unit = "short";
                stacked = true;
                noValue = "Awaiting Nx runs";
                colors = {
                  "Local Hit" = color.success;
                  "Remote Hit" = color.primary;
                  "Miss" = color.danger;
                };
                targets = [
                  (vmTarget {
                    expr = ''sum(sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status="local"}[$__rate_interval]))'';
                    legendFormat = "Local Hit";
                  })
                  (vmTarget {
                    expr = ''sum(sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status="remote"}[$__rate_interval]))'';
                    legendFormat = "Remote Hit";
                  })
                  (vmTarget {
                    expr = ''sum(sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status="miss"}[$__rate_interval]))'';
                    legendFormat = "Miss";
                  })
                ];
              })
              (barGauge {
                title = "Hit Rate by Host";
                description = "Combined local + remote Nx cache hit rate per workstation, server, and CI runner.";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "Awaiting Nx runs";
                targets = [
                  (vmTarget {
                    expr = ''sum by (host_name) (sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status=~"local|remote"}[$__range])) / clamp_min(sum by (host_name) (sum_over_time(nx_task_executions_total{${taskSelector}}[$__range])), 1)'';
                    legendFormat = "{{host_name}}";
                    instant = true;
                  })
                ];
              })
            ];
          }
          {
            h = 8;
            panels = [
              (barGauge {
                title = "Hit Rate by Project";
                description = "Nx cache hit rate broken down by workspace project.";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "Awaiting Nx runs";
                targets = [
                  (vmTarget {
                    expr = ''sum by (nx_project) (sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status=~"local|remote"}[$__range])) / clamp_min(sum by (nx_project) (sum_over_time(nx_task_executions_total{${taskSelector}}[$__range])), 1)'';
                    legendFormat = "{{nx_project}}";
                    instant = true;
                  })
                ];
              })
              (barGauge {
                title = "Hit Rate by Target";
                description = "Nx cache hit rate broken down by task target.";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "Awaiting Nx runs";
                targets = [
                  (vmTarget {
                    expr = ''sum by (nx_target) (sum_over_time(nx_task_executions_total{${taskSelector}, nx_cache_status=~"local|remote"}[$__range])) / clamp_min(sum by (nx_target) (sum_over_time(nx_task_executions_total{${taskSelector}}[$__range])), 1)'';
                    legendFormat = "{{nx_target}}";
                    instant = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Recent Runs & Fleet Pulse";
        rows = [
          {
            h = 8;
            panels = [
              (logs {
                title = "Recent Nx Runs & Cache Events";
                description = "Structured Nx run logs and nx-cache service logs from VictoriaLogs.";
                targets = [
                  (vlTarget {
                    expr = ''service.name:in(nx, nx-cache) OR journald._SYSTEMD_UNIT:="nx-cache.service"'';
                    maxLines = 100;
                  })
                ];
              })
              (timeSeries {
                title = "Fleet CPU & Memory Pulse (Derby & Mac)";
                description = "Live CPU and memory utilization across Derby and the MacBook.";
                unit = "percentunit";
                max = 1;
                decimals = 1;
                targets = [
                  (vmTarget {
                    expr = ''1 - avg by (host_name) (system_cpu_utilization_ratio{state="idle"})'';
                    legendFormat = "{{host_name}} CPU";
                  })
                  (vmTarget {
                    expr = ''sum by (host_name) (system_memory_utilization_ratio{state="used"})'';
                    legendFormat = "{{host_name}} Memory";
                  })
                ];
              })
            ];
          }
        ];
      }
    ];
  };

  # --- [HOSTS_DASHBOARD] ----------------------------------------------------------------

  realMountpoints = "^/(dev|proc|sys|run|private/var/run|System/Developer|Volumes/Recovery|System/Volumes/(VM|Preboot|Update|xarts|iSCPreboot|Hardware|Recovery)).*$|.*CoreDevice/DeviceFS$";

  hostsDashboard = mkDashboard {
    uid = "hosts";
    title = "Hosts (Derby & MacBook)";
    description = "OpenTelemetry hostmetrics and systemd journal logs across Derby and the MacBook.";
    tags = [
      "hosts"
      "infrastructure"
      "derby"
      "macbook"
    ];
    variables = [
      (queryVar {
        name = "host";
        label = "Host";
        query = "label_values(system_memory_utilization_ratio, host_name)";
      })
    ];
    sections = [
      {
        title = "Fleet Summary";
        rows = [
          {
            h = 4;
            panels = [
              (stat {
                title = "Hosts Reporting";
                unit = "short";
                decimals = 0;
                graphMode = "none";
                thresholds = thresholds.accent color.success;
                targets = [
                  (vmTarget {
                    expr = ''count(count by (host_name) (system_memory_utilization_ratio{host_name=~"$host"}))'';
                    legendFormat = "Hosts";
                    instant = true;
                  })
                ];
              })
              (stat {
                title = "Avg CPU Utilization";
                unit = "percentunit";
                decimals = 1;
                thresholds = thresholds.utilization;
                targets = [
                  (vmTarget {
                    expr = ''avg(1 - avg by (host_name) (system_cpu_utilization_ratio{host_name=~"$host", state="idle"}))'';
                    legendFormat = "CPU";
                  })
                ];
              })
              (stat {
                title = "Avg Memory Used";
                unit = "percentunit";
                decimals = 1;
                thresholds = thresholds.utilization;
                targets = [
                  (vmTarget {
                    expr = ''avg(sum by (host_name) (system_memory_utilization_ratio{host_name=~"$host", state="used"}))'';
                    legendFormat = "Memory";
                  })
                ];
              })
              (stat {
                title = "Peak Root Disk Used";
                unit = "percentunit";
                decimals = 1;
                thresholds = thresholds.utilization;
                targets = [
                  (vmTarget {
                    expr = ''max(max by (host_name) (system_filesystem_utilization_ratio{host_name=~"$host", mountpoint=~"/|/System/Volumes/Data"}))'';
                    legendFormat = "Root Disk";
                  })
                ];
              })
              (stat {
                title = "Peak Load (1m)";
                unit = "short";
                decimals = 2;
                thresholds = thresholds.accent color.info;
                targets = [
                  (vmTarget {
                    expr = ''max(system_cpu_load_average_1m{host_name=~"$host"})'';
                    legendFormat = "Load 1m";
                  })
                ];
              })
              (stat {
                title = "Longest Uptime";
                unit = "dtdurations";
                decimals = 0;
                graphMode = "none";
                thresholds = thresholds.accent color.primary;
                targets = [
                  (vmTarget {
                    expr = ''max(system_uptime_seconds{host_name=~"$host"})'';
                    legendFormat = "Uptime";
                    instant = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Compute & Memory";
        rows = [
          {
            h = 8;
            panels = [
              (timeSeries {
                title = "CPU Utilization by Host";
                description = "Total non-idle CPU utilization alongside user and kernel time.";
                unit = "percentunit";
                max = 1;
                decimals = 1;
                targets = [
                  (vmTarget {
                    expr = ''1 - avg by (host_name) (system_cpu_utilization_ratio{host_name=~"$host", state="idle"})'';
                    legendFormat = "{{host_name}} total";
                  })
                  (vmTarget {
                    expr = ''avg by (host_name) (system_cpu_utilization_ratio{host_name=~"$host", state="user"})'';
                    legendFormat = "{{host_name}} user";
                  })
                  (vmTarget {
                    expr = ''avg by (host_name) (system_cpu_utilization_ratio{host_name=~"$host", state="system"})'';
                    legendFormat = "{{host_name}} system";
                  })
                ];
              })
              (timeSeries {
                title = "Memory Usage by Host";
                description = "Physical memory split into active used, cached/inactive, and free.";
                unit = "bytes";
                targets = [
                  (vmTarget {
                    expr = ''sum by (host_name) (system_memory_usage_bytes{host_name=~"$host", state="used"})'';
                    legendFormat = "{{host_name}} used";
                  })
                  (vmTarget {
                    expr = ''sum by (host_name) (system_memory_usage_bytes{host_name=~"$host", state=~"cached|buffered|inactive"})'';
                    legendFormat = "{{host_name}} cache/inactive";
                  })
                  (vmTarget {
                    expr = ''sum by (host_name) (system_memory_usage_bytes{host_name=~"$host", state="free"})'';
                    legendFormat = "{{host_name}} free";
                  })
                ];
              })
            ];
          }
          {
            h = 7;
            panels = [
              (timeSeries {
                title = "CPU Load Average (1m / 5m / 15m)";
                unit = "short";
                decimals = 2;
                targets = [
                  (vmTarget {
                    expr = ''system_cpu_load_average_1m{host_name=~"$host"}'';
                    legendFormat = "{{host_name}} 1m";
                  })
                  (vmTarget {
                    expr = ''system_cpu_load_average_5m{host_name=~"$host"}'';
                    legendFormat = "{{host_name}} 5m";
                  })
                  (vmTarget {
                    expr = ''system_cpu_load_average_15m{host_name=~"$host"}'';
                    legendFormat = "{{host_name}} 15m";
                  })
                ];
              })
              (timeSeries {
                title = "Swap / Paging Usage";
                unit = "bytes";
                targets = [
                  (vmTarget {
                    expr = ''sum by (host_name) (system_paging_usage_bytes{host_name=~"$host", state="used"})'';
                    legendFormat = "{{host_name}} swap used";
                  })
                  (vmTarget {
                    expr = ''sum by (host_name) (system_paging_usage_bytes{host_name=~"$host"})'';
                    legendFormat = "{{host_name}} swap total";
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Storage & Network";
        rows = [
          {
            h = 8;
            panels = [
              (barGauge {
                title = "Filesystem Utilization";
                unit = "percentunit";
                thresholds = thresholds.utilization;
                targets = [
                  (vmTarget {
                    expr = ''max by (host_name, mountpoint) (system_filesystem_utilization_ratio{host_name=~"$host", mountpoint!~"${realMountpoints}"})'';
                    legendFormat = "{{host_name}} {{mountpoint}}";
                    instant = true;
                  })
                ];
              })
              (timeSeries {
                title = "Disk I/O Throughput";
                unit = "Bps";
                targets = [
                  (vmTarget {
                    expr = ''sum by (host_name, direction) (rate(system_disk_io_bytes_total{host_name=~"$host"}[$__rate_interval]))'';
                    legendFormat = "{{host_name}} {{direction}}";
                  })
                ];
              })
              (timeSeries {
                title = "Network Throughput";
                unit = "Bps";
                targets = [
                  (vmTarget {
                    expr = ''sum by (host_name, direction) (rate(system_network_io_bytes_total{host_name=~"$host", device!~"lo.*|utun.*|awdl.*|llw.*|anpi.*"}[$__rate_interval]))'';
                    legendFormat = "{{host_name}} {{direction}}";
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "System Logs";
        rows = [
          {
            h = 8;
            panels = [
              (logs {
                title = "Derby Systemd Journal";
                description = "Live systemd journal entries collected via OTel journald receiver into VictoriaLogs.";
                targets = [
                  (vlTarget {
                    expr = ''host.name:="derby"'';
                    maxLines = 150;
                  })
                ];
              })
            ];
          }
        ];
      }
    ];
  };

  # --- [NX_CACHE_SERVICE_DASHBOARD] -----------------------------------------------------

  nxCacheServiceDashboard = mkDashboard {
    uid = "nx-cache-service";
    title = "Nx Cache Service";
    description = "Operational telemetry for the nx-cache artifact cache server on Derby (local NVMe LRU + Cloudflare R2).";
    tags = [
      "nx-cache"
      "service"
      "derby"
    ];
    sections = [
      {
        title = "Service Health";
        rows = [
          {
            h = 5;
            panels = [
              (gauge {
                title = "Overall Hit Rate";
                unit = "percentunit";
                thresholds = thresholds.hitRate;
                noValue = "0%";
                targets = [
                  (vmTarget {
                    expr = ''sum(increase(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit"}[$__range])) / clamp_min(sum(increase(cache_requests_total{service_name="nx-cache", cache_operation="get"}[$__range])), 1)'';
                    legendFormat = "Hit Rate";
                    instant = true;
                  })
                ];
              })
              (gauge {
                title = "NVMe Occupancy";
                unit = "percentunit";
                thresholds = thresholds.utilization;
                targets = [
                  (vmTarget {
                    expr = ''cache_disk_usage_bytes{service_name="nx-cache"} / clamp_min(cache_disk_limit_bytes{service_name="nx-cache"}, 1)'';
                    legendFormat = "NVMe Used %";
                    instant = true;
                  })
                ];
              })
              (stat {
                title = "NVMe Disk Used";
                unit = "bytes";
                decimals = 1;
                thresholds = thresholds.accent color.primary;
                targets = [
                  (vmTarget {
                    expr = ''cache_disk_usage_bytes{service_name="nx-cache"}'';
                    legendFormat = "Used";
                  })
                ];
              })
              (stat {
                title = "Cached Artifacts";
                unit = "short";
                decimals = 0;
                thresholds = thresholds.accent color.info;
                targets = [
                  (vmTarget {
                    expr = ''cache_disk_entries{service_name="nx-cache"}'';
                    legendFormat = "Entries";
                  })
                ];
              })
              (stat {
                title = "R2 Upload Queue";
                unit = "short";
                decimals = 0;
                thresholds = thresholds.accent color.structural;
                targets = [
                  (vmTarget {
                    expr = ''cache_upload_queue_depth{service_name="nx-cache"}'';
                    legendFormat = "Queued";
                  })
                ];
              })
              (stat {
                title = "Failures & Corrupt Evictions";
                unit = "short";
                decimals = 0;
                graphMode = "none";
                thresholds = thresholds.errorCount;
                noValue = "0";
                targets = [
                  (vmTarget {
                    expr = ''(sum(increase(cache_upload_failures_total{service_name="nx-cache"}[$__range])) or vector(0)) + (sum(increase(cache_disk_evictions_total{service_name="nx-cache", cache_eviction_reason="corrupt"}[$__range])) or vector(0))'';
                    legendFormat = "Errors";
                    instant = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Request Rate & Latency";
        rows = [
          {
            h = 8;
            panels = [
              (timeSeries {
                title = "Request Rate by Operation & Tier";
                unit = "reqps";
                stacked = true;
                colors = {
                  "GET · Disk Hit" = color.success;
                  "GET · R2 Hit" = color.primary;
                  "PUT · Stored" = color.structural;
                  "GET · Miss" = color.warning;
                  "Error" = color.danger;
                };
                targets = [
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit", cache_tier="disk"}[$__rate_interval]))'';
                    legendFormat = "GET · Disk Hit";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="hit", cache_tier="r2"}[$__rate_interval]))'';
                    legendFormat = "GET · R2 Hit";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="put", cache_outcome="stored"}[$__rate_interval]))'';
                    legendFormat = "PUT · Stored";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_operation="get", cache_outcome="miss"}[$__rate_interval]))'';
                    legendFormat = "GET · Miss";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_requests_total{service_name="nx-cache", cache_outcome="error"}[$__rate_interval]))'';
                    legendFormat = "Error";
                  })
                ];
              })
              (timeSeries {
                title = "Request Latency (p50 / p95 / p99)";
                unit = "s";
                colors = {
                  "Disk Hit p50" = color.success;
                  "Disk Hit p95" = color.primary;
                  "R2 Hit p95" = color.warning;
                  "Put p95" = color.structural;
                  "Overall p99" = color.danger;
                };
                targets = [
                  (vmTarget {
                    expr = ''histogram_quantile(0.50, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="disk", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "Disk Hit p50";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="disk", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "Disk Hit p95";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", cache_tier="r2", cache_outcome="hit"}[$__rate_interval])))'';
                    legendFormat = "R2 Hit p95";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache", http_request_method="PUT"}[$__rate_interval])))'';
                    legendFormat = "Put p95";
                    exemplar = true;
                  })
                  (vmTarget {
                    expr = ''histogram_quantile(0.99, sum by (le) (rate(http_server_request_duration_seconds_bucket{service_name="nx-cache"}[$__rate_interval])))'';
                    legendFormat = "Overall p99";
                    exemplar = true;
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "Bandwidth & Local NVMe LRU";
        rows = [
          {
            h = 8;
            panels = [
              (timeSeries {
                title = "Artifact Bandwidth by Tier & Direction";
                unit = "Bps";
                colors = {
                  "Transmit · Disk" = color.success;
                  "Transmit · R2" = color.primary;
                  "Receive · Put" = color.structural;
                };
                targets = [
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="transmit", cache_tier="disk"}[$__rate_interval]))'';
                    legendFormat = "Transmit · Disk";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="transmit", cache_tier="r2"}[$__rate_interval]))'';
                    legendFormat = "Transmit · R2";
                  })
                  (vmTarget {
                    expr = ''sum(rate(cache_io_bytes_total{service_name="nx-cache", network_io_direction="receive"}[$__rate_interval]))'';
                    legendFormat = "Receive · Put";
                  })
                ];
              })
              (timeSeries {
                title = "Local NVMe Usage vs Capacity";
                unit = "bytes";
                colors = {
                  "NVMe Used" = color.primary;
                  "NVMe Limit" = color.muted;
                };
                targets = [
                  (vmTarget {
                    expr = ''cache_disk_usage_bytes{service_name="nx-cache"}'';
                    legendFormat = "NVMe Used";
                  })
                  (vmTarget {
                    expr = ''cache_disk_limit_bytes{service_name="nx-cache"}'';
                    legendFormat = "NVMe Limit";
                  })
                ];
              })
            ];
          }
        ];
      }
      {
        title = "R2 Replication & Service Logs";
        rows = [
          {
            h = 7;
            panels = [
              (timeSeries {
                title = "Upload Queue, Failures & Evictions";
                unit = "short";
                colors = {
                  "Upload Queue Depth" = color.structural;
                  "Capacity Evictions" = color.warning;
                  "Corrupt Evictions" = color.danger;
                  "Upload Failures" = color.attention;
                };
                targets = [
                  (vmTarget {
                    expr = ''cache_upload_queue_depth{service_name="nx-cache"}'';
                    legendFormat = "Upload Queue Depth";
                  })
                  (vmTarget {
                    expr = ''sum(increase(cache_disk_evictions_total{service_name="nx-cache", cache_eviction_reason="capacity"}[$__rate_interval]))'';
                    legendFormat = "Capacity Evictions";
                  })
                  (vmTarget {
                    expr = ''sum(increase(cache_disk_evictions_total{service_name="nx-cache", cache_eviction_reason="corrupt"}[$__rate_interval]))'';
                    legendFormat = "Corrupt Evictions";
                  })
                  (vmTarget {
                    expr = ''sum(increase(cache_upload_failures_total{service_name="nx-cache"}[$__rate_interval]))'';
                    legendFormat = "Upload Failures";
                  })
                ];
              })
              (logs {
                title = "nx-cache Service Logs";
                targets = [
                  (vlTarget {
                    expr = ''journald._SYSTEMD_UNIT:="nx-cache.service" OR service.name:="nx-cache"'';
                    maxLines = 100;
                  })
                ];
              })
            ];
          }
        ];
      }
    ];
  };
in

# --- [OUTPUTS] --------------------------------------------------------------------------

pkgs.linkFarm "grafana-dashboards" [
  {
    name = "Build/nx-cache.json";
    path = json.generate "nx-cache.json" nxCacheDashboard;
  }
  {
    name = "Infrastructure/hosts.json";
    path = json.generate "hosts.json" hostsDashboard;
  }
  {
    name = "Services/nx-cache-service.json";
    path = json.generate "nx-cache-service.json" nxCacheServiceDashboard;
  }
]
