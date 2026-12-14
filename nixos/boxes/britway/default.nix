{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.britway) prefixes domain pubV4 assignedV6;
in
{
  nixos.systems.britway = {
    system = "x86_64-linux";
    nixpkgs = "mine";

    assignments = {
      vultr = {
        inherit domain;
        ipv4 = {
          address = pubV4;
          mask = 23;
          gateway = "45.76.140.1";
        };
        ipv6 = {
          iid = "::1";
          address = "2001:19f0:7402:128b::1";
        };
      };
      mesh = {
        name = "mesh.britway";
        domain = "lon1.${lib.my.c.as211024.domain}";
        ipv4 = {
          address = net.cidr.host 5 prefixes.mesh.v4;
          mask = net.cidr.length prefixes.mesh.v4;
          gateway = null;
        };
        ipv6.address = net.cidr.host ((2*65536*65536*65536) + 1) prefixes.mesh.v6;
      };
    };

    configuration = { lib, pkgs, modulesPath, config, assignments, allAssignments, ... }:
      let
        inherit (lib) mkMerge mkForce;
        inherit (lib.my) networkdAssignment;
      in
      {
        imports = [
          "${modulesPath}/profiles/qemu-guest.nix"
          ./bgp.nix
          ./nginx.nix
          ./tailscale.nix
        ];

        config = mkMerge [
          {
            boot = {
              initrd.availableKernelModules = [ "ata_piix" "uhci_hcd" "sr_mod" ];
              # Send ICMP errors (such as traceroute hops) from the address of the interface the
              # packet arrived on, as carriers do
              kernel.sysctl."net.ipv4.icmp_errors_use_inbound_ifaddr" = 1;
              loader = {
                systemd-boot.enable = false;
                grub = {
                  enable = true;
                  device = "/dev/vda";
                };
              };
            };

            fileSystems = {
              "/boot" = {
                device = "/dev/disk/by-partuuid/c557ef12-da44-41d1-84f5-d32a711feefd";
                fsType = "ext4";
              };
              "/nix" = {
                device = "/dev/disk/by-partuuid/d42d0853-b054-4104-8afd-6d36287c7ca3";
                fsType = "ext4";
              };
              "/persist" = {
                device = "/dev/disk/by-partuuid/f14fbcf4-5242-456b-a4db-ef15d053d62e";
                fsType = "ext4";
                neededForBoot = true;
              };
            };

            services = {
              iperf3 = {
                enable = true;
                openFirewall = true;
              };
            };

            networking = { inherit domain; };

            systemd.network = {
              config = {
                routeTables = {
                  ts-extra = 1337;
                  ${lib.my.c.as211024.meshTable.name} = lib.my.c.as211024.meshTable.id;
                };
              };

              links = {
                "10-veth0" = {
                  matchConfig.PermanentMACAddress = "56:00:04:ac:6e:06";
                  linkConfig.Name = "veth0";
                };
              };

              networks = {
                "20-veth0" = mkMerge [
                  (networkdAssignment "veth0" assignments.vultr)
                  {
                    address = [ "${assignedV6}/64" ];
                  }
                ];
                "90-l2mesh-mesh" = mkMerge [
                  (networkdAssignment "mesh" assignments.mesh)
                  (lib.my.c.as211024.meshReplyRouting { gateway = allAssignments.estuary.mesh.ipv4.address; })
                  {
                    matchConfig.Name = "mesh";
                    # The routing policy rule below holds this link in "configuring" until
                    # tailscale0 exists, and tailscaled only starts once the network is online
                    linkConfig.RequiredForOnline = "no";
                    networkConfig.IPv6AcceptRA = mkForce false;
                    routes = [
                      {
                        Destination = lib.my.c.colony.prefixes.all.v4;
                        Gateway = allAssignments.estuary.mesh.ipv4.address;
                        # Fallback for the route from iBGP
                        Metric = lib.my.c.as211024.meshStaticMetric;
                      }
                      {
                        Destination = lib.my.c.home.prefixes.all.v4;
                        Gateway = lib.my.c.home.vips.mesh.v4;
                        # Fallback for the route from iBGP
                        Metric = lib.my.c.as211024.meshStaticMetric;
                      }

                      {
                        # Just when routing traffic from Tailscale nodes, otherwise use WAN
                        Destination = lib.my.c.colony.prefixes.all.v6;
                        Gateway = allAssignments.estuary.mesh.ipv6.address;
                        Table = "ts-extra";
                      }
                    ];
                    routingPolicyRules = [
                      {
                        IncomingInterface = "tailscale0";
                        To = lib.my.c.colony.prefixes.all.v6;
                        Table = "ts-extra";
                      }
                    ];
                  }
                ];
              };
            };

            my = {
              server.enable = true;
              monitoring.scraper.blackbox = {
                enable = true;
                probes = {
                  icmp-mesh = {
                    module = "icmp";
                    scrapeInterval = "30s";
                    targets = lib.filter
                      (t: t.target != assignments.mesh.ipv4.address)
                      (lib.my.c.monitoring.interSiteProbeTargets allAssignments);
                  };
                  icmp-internet = {
                    module = "icmp";
                    scrapeInterval = "30s";
                    targets = lib.my.c.monitoring.internetProbeTargets;
                  };
                };
              };
              secrets = {
                key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAmXC9egI46Qtaiifhq2I+rv2s1yPyzTlO4BHzUb+3Su";
                files = {
                  "l2mesh/mesh.key" = {};
                };
              };
              vpns = {
                l2.pskFiles = {
                  mesh = config.age.secrets."l2mesh/mesh.key".path;
                };
              };

              firewall = {
                trustedInterfaces = [ "tailscale0" ];
                extraRules = ''
                  table inet filter {
                    ${lib.my.c.as211024.nftAntiSpoof "veth0"}

                    chain forward {
                      ${lib.my.c.as211024.nftTrust}
                      oifname mesh accept
                    }
                  }
                  table inet nat {
                    chain postrouting {
                      iifname tailscale0 oifname veth0 snat ip to ${assignments.vultr.ipv4.address}
                      iifname tailscale0 oifname veth0 snat ip6 to ${assignments.mesh.ipv6.address}
                    }
                  }
                '';
              };
            };
          }
        ];
      };
  };
}
