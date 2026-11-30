{ assignments, allAssignments, ... }:
{
  config = {
    # RPKI validator for both edge routers: britway reaches it over the mesh, and `middleman`
    # publishes the UI (nothing else may reach its HTTP server directly)
    services.routinator = {
      enable = true;
      settings = {
        rtr-listen = [
          "127.0.0.1:3323"
          "[::1]:3323"
          "${assignments.as211024.ipv4.address}:3323"
          "[${assignments.as211024.ipv6.address}]:3323"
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

    my.firewall.extraRules = ''
      table inet filter {
        chain input {
          iifname as211024 tcp dport 3323 accept
          iifname base ip saddr ${allAssignments.middleman.internal.ipv4.address} tcp dport 8323 accept
          iifname base ip6 saddr ${allAssignments.middleman.internal.ipv6.address} tcp dport 8323 accept
        }
      }
    '';
  };
}
