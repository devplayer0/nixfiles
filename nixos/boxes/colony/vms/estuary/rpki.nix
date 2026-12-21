{ lib, assignments, allAssignments, ... }:
let
  inherit (lib.my.nft) matchInet;
in
{
  config = {
    # RPKI validator for both edge routers: britway reaches it over the mesh, `middleman`
    # publishes the UI, `heimdall` scrapes `/metrics` (nothing else may reach its HTTP server) and
    # `treehouse` on `heimdall` validates routes over RTR.
    services.routinator = {
      enable = true;
      settings = {
        rtr-listen = [
          "127.0.0.1:3323"
          "[::1]:3323"
          "${assignments.mesh.ipv4.address}:3323"
          "[${assignments.mesh.ipv6.address}]:3323"
          "${assignments.base.ipv4.address}:3323"
          "[${assignments.base.ipv6.address}]:3323"
        ];
        http-listen = [
          "127.0.0.1:8323"
          "${assignments.base.ipv4.address}:8323"
          "[${assignments.base.ipv6.address}]:8323"
        ];
      };
    };
    # Retry if the addresses aren't up yet
    systemd.services.routinator.serviceConfig.RestartSec = 5;

    my = {
      monitoring.extraTargets = [
        {
          job = "routinator";
          port = 8323;
        }
      ];

      firewall.extraRules = ''
        table inet filter {
          chain input {
            iifname mesh tcp dport 3323 accept
            ${matchInet allAssignments.heimdall.internal (fam: addr: "iifname base ${fam} saddr ${addr} tcp dport 3323 accept")}
            ${matchInet allAssignments.middleman.internal (fam: addr: "iifname base ${fam} saddr ${addr} tcp dport 8323 accept")}
          }
        }
      '';
    };
  };
}
