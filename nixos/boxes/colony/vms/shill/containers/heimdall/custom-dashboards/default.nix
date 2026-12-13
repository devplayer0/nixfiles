{ pkgs }:
let
  dashLib = import ./lib.nix { inherit pkgs; };

  dashboards = {
    "overview.json" = import ./overview.nix dashLib;
    "storage-backups.json" = import ./storage-backups.nix dashLib;
    "home-router-ha.json" = import ./home-router-ha.nix dashLib;
    "home-network-gear.json" = import ./home-network-gear.nix dashLib;
    "bgp-routing.json" = import ./bgp-routing.nix dashLib;
    "mesh-latency.json" = import ./mesh-latency.nix dashLib;
    "nginx-vts.json" = import ./nginx-vts.nix dashLib;
    "postgresql.json" = import ./postgresql.nix dashLib;
    "synapse.json" = import ./synapse.nix dashLib;
    "gitea.json" = import ./gitea.nix dashLib;
    "garage.json" = import ./garage.nix dashLib;
    "routinator.json" = import ./routinator.nix dashLib;
    "network-auth-services.json" = import ./network-auth-services.nix dashLib;
    "home-assistant.json" = import ./home-assistant.nix dashLib;
  };
in
pkgs.linkFarm "heimdall-grafana-custom-dashboards" (
  map (name: { inherit name; path = dashboards.${name}; }) (builtins.attrNames dashboards)
)
