{ pkgs }:
let
  inherit (builtins) concatLists length listToAttrs map toJSON;

  ds = {
    type = "prometheus";
    uid = "victoriametrics";
  };

  queryVar = { name, label ? name, query, includeAll ? true, multi ? true }: {
    inherit name label includeAll multi;
    type = "query";
    datasource = ds;
    definition = query;
    query = {
      qryType = 1;
      inherit query;
      refId = "StandardVariableQuery";
    };
    refresh = 1;
    sort = 1;
    allValue = if includeAll then ".*" else null;
    current =
      if includeAll then {
        selected = true;
        text = if multi then [ "All" ] else "All";
        value = if multi then [ "$__all" ] else "$__all";
      } else { };
  };

  mkTarget = { expr, legend ? "", refId ? "A", instant ? false, format ? null }:
    {
      datasource = ds;
      inherit expr refId instant;
      legendFormat = legend;
    } // (if format != null then { inherit format; } else { });

  # Auto-layout panels into 24-column rows, assigning monotonic panel IDs.
  layoutPanels = panels:
    let
      step = acc: p:
        let
          w = p.w or 12;
          h = p.h or 8;
          isRow = (p.type or "") == "row";
          fits = !isRow && (acc.x + w <= 24);
          x = if isRow || !fits then 0 else acc.x;
          y = if isRow || !fits then acc.y + acc.rowH else acc.y;
          nextX = if isRow then 0 else x + w;
          nextY = if isRow then y + 1 else y;
          nextRowH = if isRow then 0 else (if fits then (if h > acc.rowH then h else acc.rowH) else h);
          panel = (builtins.removeAttrs p [ "w" "h" ]) // {
            id = acc.id;
            gridPos = { inherit x y w; h = if isRow then 1 else h; };
          };
        in
        {
          id = acc.id + 1;
          x = nextX;
          y = nextY;
          rowH = nextRowH;
          out = acc.out ++ [ panel ];
        };
    in
    (builtins.foldl' step { id = 1; x = 0; y = 0; rowH = 0; out = [ ]; } panels).out;

  row = title: {
    type = "row";
    inherit title;
    w = 24;
    h = 1;
    collapsed = false;
    panels = [ ];
  };

  stat = {
    title,
    expr,
    legend ? "",
    unit ? "short",
    w ? 6,
    h ? 4,
    mappings ? [ ],
    thresholds ? null,
    colorMode ? "value",
    graphMode ? "none",
    reduce ? "lastNotNull",
  }: {
    type = "stat";
    inherit title w h;
    datasource = ds;
    targets = [ (mkTarget { inherit expr legend; }) ];
    options = {
      inherit colorMode graphMode;
      justifyMode = "auto";
      orientation = "auto";
      reduceOptions = {
        calcs = [ reduce ];
        fields = "";
        values = false;
      };
    };
    fieldConfig = {
      defaults = {
        inherit unit mappings;
      } // (if thresholds != null then { inherit thresholds; } else { });
      overrides = [ ];
    };
  };

  timeseries = {
    title,
    targets,
    unit ? "short",
    w ? 12,
    h ? 8,
    min ? null,
    max ? null,
    stack ? false,
    fillOpacity ? 10,
    legendCalcs ? [ "lastNotNull" "max" ],
    legendSortBy ? "Last *",
    legendSortDesc ? true,
    overrides ? [ ],
  }: {
    type = "timeseries";
    inherit title w h;
    datasource = ds;
    targets = builtins.genList
      (i:
        let
          t = builtins.elemAt targets i;
          refId = builtins.elemAt [ "A" "B" "C" "D" "E" "F" ] i;
        in
        mkTarget (t // { inherit refId; }))
      (length targets);
    options = {
      legend = {
        displayMode = "table";
        placement = "bottom";
        calcs = legendCalcs;
      } // (if legendSortBy != null then { sortBy = legendSortBy; sortDesc = legendSortDesc; } else { });
      tooltip = {
        mode = "multi";
        sort = "desc";
      };
    };
    fieldConfig = {
      defaults = {
        inherit unit;
        custom = {
          drawStyle = "line";
          lineInterpolation = "linear";
          lineWidth = 1;
          inherit fillOpacity;
          spanNulls = false;
          stacking = {
            group = "A";
            mode = if stack then "normal" else "none";
          };
        };
      }
      // (if min != null then { inherit min; } else { })
      // (if max != null then { inherit max; } else { });
      inherit overrides;
    };
  };

  table = {
    title,
    targets,
    w ? 24,
    h ? 8,
    transformations ? [ ],
    overrides ? [ ],
    unit ? "short",
    sortBy ? [ ],
  }: {
    type = "table";
    inherit title w h transformations;
    datasource = ds;
    targets = builtins.genList
      (i:
        let
          t = builtins.elemAt targets i;
          refId = builtins.elemAt [ "A" "B" "C" "D" "E" "F" ] i;
        in
        mkTarget (t // { inherit refId; instant = true; format = "table"; }))
      (length targets);
    options = {
      showHeader = true;
      cellHeight = "sm";
    } // (if sortBy != [ ] then { inherit sortBy; } else { });
    fieldConfig = {
      defaults = { inherit unit; };
      inherit overrides;
    };
  };

  upDownMappings = [
    {
      type = "value";
      options = {
        "0" = { text = "DOWN"; color = "red"; };
        "1" = { text = "UP"; color = "green"; };
      };
    }
  ];

  upDownThresholds = {
    mode = "absolute";
    steps = [
      { color = "red"; value = null; }
      { color = "green"; value = 1; }
    ];
  };

  okWarnCrit = warn: crit: {
    mode = "absolute";
    steps = [
      { color = "green"; value = null; }
      { color = "yellow"; value = warn; }
      { color = "red"; value = crit; }
    ];
  };

  # Encodes active home router mastership: 0=NONE, 1=river, 2=stream, 3=SPLIT-BRAIN.
  vrrpMasterExpr = family:
    "(max(keepalived_vrrp_master{instance=\"river\", exported_instance=\"${family}\"}) or vector(0))"
    + " + 2 * (max(keepalived_vrrp_master{instance=\"stream\", exported_instance=\"${family}\"}) or vector(0))";

  vrrpMasterMappings = [
    {
      type = "value";
      options = {
        "0" = { text = "NONE"; color = "red"; };
        "1" = { text = "river"; color = "green"; };
        "2" = { text = "stream"; color = "blue"; };
        "3" = { text = "SPLIT-BRAIN"; color = "red"; };
      };
    }
  ];

  vrrpMasterThresholds = {
    mode = "absolute";
    steps = [
      { color = "red"; value = null; }
      { color = "green"; value = 1; }
      { color = "blue"; value = 2; }
      { color = "red"; value = 3; }
    ];
  };

  mkDashboard = { uid, title, tags ? [ ], vars ? [ ], panels, timeFrom ? "now-6h" }:
    pkgs.writeText "${uid}.json" (toJSON {
      inherit uid title tags;
      schemaVersion = 39;
      version = 1;
      editable = false;
      refresh = "30s";
      time = {
        from = timeFrom;
        to = "now";
      };
      templating.list = vars;
      panels = layoutPanels panels;
    });
in
{
  inherit
    ds
    queryVar
    mkTarget
    layoutPanels
    row
    stat
    timeseries
    table
    upDownMappings
    upDownThresholds
    okWarnCrit
    vrrpMasterExpr
    vrrpMasterMappings
    vrrpMasterThresholds
    mkDashboard;
}
