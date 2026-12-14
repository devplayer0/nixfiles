{ lib, pkgs, config, assignments, ... }:
let
  inherit (lib) flatten optional mkIf mkDefault mkMerge;
  inherit (lib.my) mkBoolOpt';

  cfg = config.my.network;
in
{
  options.my.network.bbr = mkBoolOpt' false
    ("Whether to use BBR congestion control for TCP connections this box sends. Unlike the default " +
    "(CUBIC), BBR doesn't treat packet loss as congestion, so it keeps throughput up on lossy paths. " +
    "It has no effect on traffic the box forwards.");

  config = mkMerge [
    {
      networking = {
        domain = mkDefault "int.${lib.my.c.pubDomain}";
        useDHCP = false;
        enableIPv6 = mkDefault true;
        useNetworkd = mkDefault true;
      };

      services.resolved = {
        settings.Resolve = {
          Domains = [ config.networking.domain ];
          # Explicitly unset fallback DNS (Nix module will not allow for a blank config)
          FallbackDNS = "";
          Cache = "no-negative";
        };
      };
    }

    (mkIf cfg.bbr {
      # BBR paces its own sending, so the default qdisc (fq_codel) stays as it is. A container's
      # network namespace copies the host's setting only when it's created, so enable this in
      # containers too for it to apply without a restart.
      boot = {
        kernelModules = [ "tcp_bbr" ];
        kernel.sysctl."net.ipv4.tcp_congestion_control" = "bbr";
      };
    })

    # A public address (`pub` assignment) sits on a dummy interface; the box's router routes it to
    # the box's address on their shared network
    (mkIf (assignments ? pub) {
      systemd.network = {
        netdevs."25-pub".netdevConfig = {
          Name = "pub";
          Kind = "dummy";
        };
        networks."50-pub" = {
          matchConfig.Name = "pub";
          address = [ "${assignments.pub.ipv4.address}/${toString assignments.pub.ipv4.mask}" ];
          linkConfig.RequiredForOnline = "no";
        };
      };
    })

    (mkIf config.my.build.isDevVM {
      networking.interfaces.eth0.useDHCP = mkDefault true;
      virtualisation = {
        forwardPorts = flatten [
          (optional config.services.openssh.openFirewall { from = "host"; host.port = 2222; guest.port = 22; })
        ];
      };
    })
  ];
}
