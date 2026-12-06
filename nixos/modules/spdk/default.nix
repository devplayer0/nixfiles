{ lib, pkgs, config, ... }:
let
  inherit (builtins) toJSON elem filter;
  inherit (lib) optional optionalAttrs mapAttrsToList imap1 mkIf withFeature;
  inherit (lib.my) mkOpt' mkBoolOpt';

  rpcOpts = with lib.types; {
    options = {
      method = mkOpt' str null "RPC method name.";
      params = mkOpt' (attrsOf unspecified) { } "RPC params";
    };
  };

  cfg = config.my.spdk;
  config' = {
    subsystems = mapAttrsToList (subsystem: c: {
      inherit subsystem;
      config = map (rpc: {
        inherit (rpc) method;
      } // (optionalAttrs (rpc.params != { }) { inherit (rpc) params; })) c;
    }) cfg.config.subsystems;
  };
  configJSON = pkgs.writeText "spdk-config.json" (toJSON config');

  # The same bdevs, but never examined (so the `gpt` module doesn't claim them) and not exported;
  # `debug.ublkDisks` are exposed locally instead
  debugConfig = {
    subsystems =
      map
        (s: if s.subsystem != "bdev" then s else s // {
          config = filter (c: !(elem c.method [ "bdev_examine" "bdev_wait_for_examine" ])) s.config;
        })
        (filter (s: s.subsystem != "nvmf") config'.subsystems)
      ++ optional (cfg.debug.ublkDisks != [ ]) {
        subsystem = "ublk";
        config = [
          { method = "ublk_create_target"; }
        ] ++ imap1 (i: bdev: {
          method = "ublk_start_disk";
          params = {
            bdev_name = bdev;
            ublk_id = i;
          };
        }) cfg.debug.ublkDisks;
      };
  };
  debugConfigJSON = pkgs.writeText "spdk-debug-config.json" (toJSON debugConfig);

  spdk = pkgs.spdk.overrideAttrs (o: {
    configureFlags = o.configureFlags ++ (map (withFeature true) [ "rdma" "ublk" ]);
    buildInputs = o.buildInputs ++ (with pkgs; [ liburing ]);
  });
  spdk-rpc = (pkgs.writeShellScriptBin "spdk-rpc" ''
    exec ${pkgs.python3}/bin/python3 ${spdk.src}/scripts/rpc.py "$@"
  '');
  spdk-setup = (pkgs.writeShellScriptBin "spdk-setup" ''
    exec ${spdk.src}/scripts/setup.sh "$@"
  '');
  spdk-debug = pkgs.writeShellApplication {
    name = "spdk-debug";
    runtimeInputs = with pkgs; [ bash python3 kmod gawk util-linux ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "I need to be root!"
        exit 1
      fi

      ${spdk.src}/scripts/setup.sh
      exec ${spdk}/bin/spdk_tgt ${cfg.extraArgs} -c ${debugConfigJSON}
    '';
  };

  monitoringEnabled = config.my.monitoring.enable && config.my.monitoring.exporters.node.enable;

  spdkMetricsCollector = pkgs.writers.writePython3 "spdk-metrics" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./metrics.py);
in
{
  options.my.spdk = with lib.types; {
    enable = mkBoolOpt' false "Whether to enable SPDK target.";
    extraArgs = mkOpt' str "" "Extra arguments to pass to spdk_tgt.";
    debug.ublkDisks = mkOpt' (listOf str) [ ]
      "Bdevs `spdk-debug` exposes as `/dev/ublkb<n>`, numbered from 1, instead of serving the config.";
    config.subsystems = mkOpt' (attrsOf (listOf (submodule rpcOpts))) { } "Subsystem config / RPCs.";
  };

  config = mkIf cfg.enable {
    boot.kernelModules = [ "ublk_drv" ];

    environment.systemPackages = [
      spdk
      spdk-setup
      spdk-rpc
      spdk-debug
    ];

    systemd = {
      services = {
        spdk-tgt = {
          description = "SPDK target";
          path = with pkgs; [
            bash
            python3
            kmod
            gawk
            util-linux
          ];
          serviceConfig = {
            ExecStartPre = "${spdk.src}/scripts/setup.sh";
            ExecStart = "${spdk}/bin/spdk_tgt ${cfg.extraArgs} -c ${configJSON}";
            # Loading the config can fail intermittently at startup; an identical retry succeeds
            Restart = "on-failure";
            RestartSec = "5s";
          };
          wantedBy = [ "multi-user.target" ];
          # Other boxes' root disks; restart by hand when they can do without them
          restartIfChanged = false;
        };

        prometheus-spdk-metrics = mkIf monitoringEnabled {
          description = "Export SPDK NVMe health and bdev metrics for node_exporter";
          after = [ "spdk-tgt.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${spdkMetricsCollector} /var/tmp/spdk.sock /run/prometheus-node-exporter/textfile/spdk.prom";
          };
        };
      };

      timers.prometheus-spdk-metrics = mkIf monitoringEnabled {
        description = "Periodically export SPDK NVMe health and bdev metrics";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "30s";
          OnUnitActiveSec = "30s";
        };
      };
    };
  };
}
