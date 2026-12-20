{ lib, pkgs, config, ... }:
let
  inherit (lib) mkIf mkMerge optional optionals concatMapStringsSep;
  inherit (lib.my) mkOpt' mkBoolOpt';

  cfg = config.my.nvme;

  hostNQN = "nqn.2014-08.org.nvmexpress:uuid:${cfg.uuid}";
  etc = prefix: {
    "${prefix}nvme/hostnqn".text = hostNQN;
    "${prefix}nvme/hostid".text = cfg.uuid;
  };

  transports = [ "rdma" ] ++ optional cfg.boot.tcpFallback "tcp";

  # Connects each transport's path to the boot subsystem that isn't already connected, so it can
  # be rerun to restore a lost path. The paths never give up reconnecting by themselves.
  connectPaths = ''
    connected() {
      for c in /sys/class/nvme/nvme*; do
        [ "$(${pkgs.coreutils}/bin/cat "$c/subsysnqn" 2>/dev/null)" = ${cfg.boot.nqn} ] && \
          [ "$(${pkgs.coreutils}/bin/cat "$c/transport")" = "$1" ] && return 0
      done
      return 1
    }

    rc=0
    ${concatMapStringsSep "\n" (t: ''
      connected ${t} || ${pkgs.nvme-cli}/bin/nvme connect -t ${t} -a ${cfg.boot.address} -n ${cfg.boot.nqn} \
        -q ${hostNQN} --ctrl-loss-tmo -1 --reconnect-delay 2 || rc=1
    '') transports}
    exit $rc
  '';
in
{
  options.my.nvme = with lib.types; {
    uuid = mkOpt' (nullOr str) null "NVMe host ID";
    boot = {
      nqn = mkOpt' (nullOr str) null "NQN to connect to on boot";
      address = mkOpt' str null "Address of NVMe-oF target.";
      tcpFallback = mkBoolOpt' false
        ("Also connect over NVMe/TCP as a second multipath path, so the disk survives the RDMA " +
        "device going away (e.g. `mlx5` on suspend). The target should mark TCP non-optimised.");
    };
  };

  config = mkIf (cfg.uuid != null) (mkMerge [ {
    environment = {
      systemPackages = [
        pkgs.nvme-cli
      ];
      etc = etc "";
    };

    boot = mkIf (cfg.boot.nqn != null) {
      # The paths share one disk only with native multipath
      kernelParams = optionals cfg.boot.tcpFallback [ "nvme_core.multipath=Y" ];

      initrd = {
        availableKernelModules = [ "rdma_cm" "iw_cm" "ib_cm" "nvme_core" "nvme_rdma" ]
          ++ optional cfg.boot.tcpFallback "nvme_tcp";
        kernelModules = [ "nvme-fabrics" ];
        systemd = {
          contents = etc "/etc/";
          extraBin = with pkgs; {
            dmesg = "${util-linux}/bin/dmesg";
            ip = "${iproute2}/bin/ip";
            nvme = "${nvme-cli}/bin/nvme";
          };

          network = {
            enable = true;
            wait-online.enable = true;
          };

          settings.Manager = {
            DefaultTimeoutStartSec = 20;
            DefaultDeviceTimeoutSec = 20;
          };

          services.connect-nvme = {
            description = "Connect NVMe-oF";
            before = [ "initrd-root-device.target" ];
            after = [ "systemd-networkd-wait-online.service" ];
            requires = [ "systemd-networkd-wait-online.service" ];

            serviceConfig = {
              Type = "oneshot";
              Restart = "on-failure";
              RestartSec = 10;
            } // (if cfg.boot.tcpFallback then { } else {
              ExecStart = "${pkgs.nvme-cli}/bin/nvme connect -t rdma -a ${cfg.boot.address} -n ${cfg.boot.nqn} -q ${hostNQN}";
            });
            script = mkIf cfg.boot.tcpFallback connectPaths;

            wantedBy = [ "initrd-root-device.target" ];
          };
        };
      };
    };
  }
  (mkIf (cfg.boot.nqn != null && cfg.boot.tcpFallback) {
    # Restore a lost path (e.g. RDMA's, which `nvme-rdma` deletes with its device) whenever an RDMA
    # device appears, as `mlx5`'s does on resume. Its binaries are reachable over the other path.
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="infiniband", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nvme-boot-paths.service"
    '';

    systemd.services.nvme-boot-paths = {
      description = "Restore NVMe-oF boot disk paths";
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = 5;
      };
      script = connectPaths;
      wantedBy = [ "multi-user.target" ];
    };
  })
  ]);
}
