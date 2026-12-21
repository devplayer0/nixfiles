index: { lib, allAssignments, ... }:
let
  inherit (builtins) elemAt;
  inherit (lib.my) net mkVLAN;
  inherit (lib.my.nft) matchDaddr;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.home) domain vlans prefixes vips routers routersPubV4 hiMTU;

  name = elemAt routers index;
  otherIndex = 1 - index;

  # The home site under the network's own domain
  netDomain = "dub1.${lib.my.c.as211024.domain}";
in
{
  nixos.systems."${name}" = {
    assignments = {
      core = {
        name = "${name}-core";
        inherit domain;
        mtu = 1500;
        ipv4 = {
          address = net.cidr.host (index + 1) prefixes.core.v4;
          gateway = null;
        };
      };
      hi = {
        name = "${name}-hi";
        inherit domain;
        mtu = 9000;
        ipv4 = {
          address = net.cidr.host (index + 1) prefixes.hi.v4;
          mask = 22;
          gateway = null;
        };
        ipv6.address = net.cidr.host (index + 1) prefixes.hi.v6;
      };
      lo = {
        name = "${name}-lo";
        inherit domain;
        mtu = 1500;
        ipv4 = {
          address = net.cidr.host (index + 1) prefixes.lo.v4;
          mask = 21;
          gateway = null;
        };
        ipv6.address = net.cidr.host (index + 1) prefixes.lo.v6;
      };
      untrusted  = {
        name = "${name}-ut";
        inherit domain;
        mtu = 1500;
        ipv4 = {
          address = net.cidr.host (index + 1) prefixes.untrusted.v4;
          mask = 24;
          gateway = null;
        };
        ipv6.address = net.cidr.host (index + 1) prefixes.untrusted.v6;
      };
      mesh = {
        name = "mesh.${name}";
        domain = netDomain;
        ipv4 = {
          address = net.cidr.host (index + 2) prefixes.mesh.v4;
          mask = net.cidr.length prefixes.mesh.v4;
          gateway = null;
        };
        ipv6 = {
          address = net.cidr.host ((1*65536*65536*65536) + index + 1) prefixes.mesh.v6;
          gateway = net.cidr.host ((2*65536*65536*65536) + 1) prefixes.mesh.v6;
        };
      };
    };

    extraAssignments = {
      router-hi.hi = {
        name = "router-hi";
        inherit domain;
        ipv4 = {
          address = vips.hi.v4;
          mask = 22;
        };
        ipv6.address = vips.hi.v6;
      };
      router-lo.lo = {
        name = "router-lo";
        inherit domain;
        ipv4 = {
          address = vips.lo.v4;
          mask = 21;
        };
        ipv6.address = vips.lo.v6;
      };
      router-ut.untrusted = {
        name = "router-ut";
        inherit domain;
        ipv4.address = vips.untrusted.v4;
        ipv6.address = vips.untrusted.v6;
      };
      router-mesh.mesh = {
        name = "mesh";
        domain = netDomain;
        ipv4.address = vips.mesh.v4;
        ipv6.address = vips.mesh.v6;
      };
    };

    configuration = { lib, pkgs, config, assignments, allAssignments, ... }:
      let
        inherit (lib) mkIf mkMerge mkForce;
        inherit (lib.my) mkOpt' networkdAssignment;
        inherit (lib.my.c) networkd;
        homeV6 = lib.my.c.as211024.aggregates.v6.home;
        pubV4 = lib.my.c.as211024.blocks.v4.home;
        # Routes to the public addresses of boxes on the network `via`, via their address on it
        pubRoutes = via:
          map
            (r: { Destination = r.prefix; Gateway = r.via; })
            (lib.my.pubRoutes { inherit allAssignments via; block = pubV4; });
      in
      {
        imports = map (m: import m index) [
          ./keepalived.nix
          ./dns.nix
          ./radvd.nix
          ./kea.nix
        ] ++ [ ./mstpd.nix ];

        # Per-box WAN-management specifics: the Virgin Media modem on stream lives on the `wan`
        # interface itself, whereas river's ONT sits on its own interface. Declared as options the
        # box sets so routing-common itself carries no modem/ONT knowledge.
        options.my.homeRouter = with lib.types; {
          dns.wanSkipBroadcasts = mkOpt' (listOf str) [ ] ''
            Broadcast addresses to exclude when auto-selecting the router's own `wan` A record,
            for extra static subnets that share the `wan` interface.
          '';
        };

        config = {
          # Send ICMP errors (such as traceroute hops) from the address of the interface the packet
          # arrived on, as carriers do
          boot.kernel.sysctl."net.ipv4.icmp_errors_use_inbound_ifaddr" = 1;

          environment = {
            systemPackages = with pkgs; [
              ethtool
              conntrack-tools
            ];
          };

          services = {
            resolved.settings.Resolve = {
              LLMNR = false;
              MulticastDNS = false;
            };

            iperf3 = {
              enable = true;
              openFirewall = true;
            };

            networkd-dispatcher = {
              enable = true;
              rules = {
                # tc filter hasn't been networkd-ified yet
                setup-wan-mirror = {
                  onState = [ "configured" ];
                  script = ''
                  #!${pkgs.runtimeShell}
                  if [ "$IFACE" = "wan-ifb" ]; then
                    ${pkgs.iproute2}/bin/tc filter add dev wan parent ffff: matchall action mirred egress redirect dev "$IFACE"
                  fi
                  '';
                };
              };
            };

            nginx.enable = true;
          };

          networking = { inherit domain; };

          # Uniform "WAN is up" gate. Consumers attach to this target (via wantedBy +
          # partOf) rather than depending on it, so it is never pulled in / prematurely
          # activated. Each box wires up how the target actually gets reached: stream
          # gates it on networkd's wait-online, river drives it from the pppd hooks.
          systemd.targets.wan-online.description = "WAN is online";

          systemd.services = {
            ipsec = {
              after = [ "wan-online.target" ];
              # strongswan/libreswan force wantedBy=multi-user.target; drop it so the
              # target is a true gate rather than mere ordering. This matters most on
              # river, where the target is hook-driven and not in the boot transaction,
              # so plain ordering wouldn't hold ipsec back at all. partOf re-loads ipsec
              # (re-orienting its connections) whenever the WAN drops and returns.
              wantedBy = mkForce [ "wan-online.target" ];
              partOf = [ "wan-online.target" ];
            };

            ipv6-clear-default-route = {
              description = "Clear IPv6 RA default route";
              after = [ "wan-online.target" ];
              wantedBy = [ "wan-online.target" ];
              partOf = [ "wan-online.target" ];
              script = ''
                # Seems like we can sometimes pick up a default route somehow...
                ${pkgs.iproute2}/bin/ip -6 route del default via fe80::1 || true
              '';
              serviceConfig.Type = "oneshot";
            };
          };

          systemd.network = {
            wait-online.enable = false;
            config = {
              networkConfig = {
                ManageForeignRoutes = false;
              };
              routeTables.${lib.my.c.as211024.meshTable.name} = lib.my.c.as211024.meshTable.id;
            };

            netdevs = mkMerge [
              {
                "25-lan" = {
                  netdevConfig = {
                    Name = "lan";
                    Kind = "bridge";
                    MTUBytes = toString hiMTU;
                  };
                  bridgeConfig.STP = true;
                };
                "25-wan-ifb".netdevConfig = {
                  Name = "wan-ifb";
                  Kind = "ifb";
                };
                "30-lan-core".netdevConfig = {
                  Name = "lan-core";
                  Kind = "macvlan";
                  MTUBytes = "1500";
                };
              }

              (mkVLAN "lan-hi" vlans.hi)
              (mkVLAN "lan-lo" vlans.lo)
              (mkVLAN "lan-untrusted" vlans.untrusted)
            ];

            networks =
            let
              mkVLANConfig = name:
              let
                iface = "lan-${name}";
              in
              {
                "60-${iface}" = mkMerge [
                  (networkdAssignment iface assignments."${name}")
                  {
                    dns = [ "127.0.0.1" "::1" ];
                    domains = [ config.networking.domain ];
                    networkConfig.IPv6AcceptRA = mkForce false;
                  }
                ];
              };
            in
            mkMerge [
              {
                # Public addresses on boxes, via their `hi` or `untrusted` addresses. The rest of
                # the block is unreachable, rather than following the default back out to
                # `estuary`.
                "60-lan-hi".routes =
                  pubRoutes "hi"
                  ++ [ { Destination = pubV4; Type = "unreachable"; } ];
                "60-lan-untrusted".routes = pubRoutes "untrusted";

                "50-lan-dave" = {
                  matchConfig.Name = "lan-dave";
                  networkConfig.Bridge = "lan";
                  bridgeConfig.Cost = 10;
                };
                "50-lan-jim" = {
                  matchConfig.Name = "lan-jim";
                  networkConfig.Bridge = "lan";
                  bridgeConfig.Cost = 100;
                };
                "55-lan" = {
                  matchConfig.Name = "lan";
                  vlan = [ "lan-hi" "lan-lo" "lan-untrusted" "wan-tunnel" ];
                  macvlan = [ "lan-core" ];
                  networkConfig = networkd.noL3;
                };
                "60-lan-core" = mkMerge [
                  (networkdAssignment "lan-core" assignments.core)
                  {
                    matchConfig.Name = "lan-core";
                    networkConfig.IPv6AcceptRA = mkForce false;
                  }
                ];

                "90-l2mesh-mesh" = mkMerge [
                  (networkdAssignment "mesh" assignments.mesh)
                  (lib.my.c.as211024.meshReplyRouting {
                    gateway = allAssignments.estuary.mesh.ipv4.address;
                    from = [ pubV4 ];
                  })
                  {
                    matchConfig.Name = "mesh";
                    networkConfig.IPv6AcceptRA = mkForce false;
                  }
                ];
              }

              (mkVLANConfig "hi")
              (mkVLANConfig "lo")
              (mkVLANConfig "untrusted")

              {
                "60-lan-hi" = {
                  routes = [
                    {
                      Destination = elemAt routersPubV4 otherIndex;
                      Gateway = net.cidr.host (otherIndex + 1) prefixes.hi.v4;
                    }
                  ];
                };
              }
            ];
          };

          my = {
            # iBGP only: estuary and britway announce our space externally
            bgp = {
              enable = true;
              # Our own address, never a VIP that moves between the routers
              routerId = assignments.core.ipv4.address;
              site = lib.my.c.as211024.bgpSites.home;
              prefixes = {
                ${prefixes.all.v4} = { announce = false; ibgp = true; };
                # The edge routers pass it on to their external sessions
                ${homeV6}.ibgp = true;
                # `estuary` announces the whole /24
                ${pubV4} = { announce = false; ibgp = true; };
              };
              statics = {
                ${prefixes.all.v4}.unreachable = true;
                ${homeV6}.unreachable = true;
                ${pubV4}.unreachable = true;
              };
              ibgp = lib.my.bgp.meshIbgp { inherit name allAssignments; exclude = routers; } // {
                enable = true;
                # Whichever router holds the mesh VIPs
                nextHop = {
                  ipv4 = vips.mesh.v4;
                  ipv6 = vips.mesh.v6;
                };
              };

              # To the looking glass
              bmp = {
                enable = true;
                station.address = allAssignments.heimdall.internal.ipv6.address;
                # Traceroute and ping from here, over the mesh
                probe = {
                  enable = true;
                  address = assignments.mesh.ipv6.address;
                };
              };
            };

            secrets = {
              files = {
                "l2mesh/mesh.key" = {};
              };
            };

            vpns = {
              l2.pskFiles = {
                mesh = config.age.secrets."l2mesh/mesh.key".path;
              };
            };
            network.bbr = true;
            firewall = {
              trustedInterfaces = [ "lan-hi" "lan-lo" ];
              udp.allowed = [ 5353 ];
              tcp.allowed = [ 5353 ];
              nat = {
                enable = true;
                externalInterface = "wan";
                # `doorman`, the home reverse proxy, on `river`'s static address. Only `river`'s:
                # `doorman` replies through the VIP holder, which is `river` while it's up.
                forwardPorts."${elemAt routersPubV4 0}" = map (port: {
                  inherit port;
                  dst = allAssignments.doorman.hi.ipv4.address;
                }) [ "http" "https" ];
              };
              extraRules =
              let
                aa = allAssignments;

                # The one exception to `untrusted` getting only the Internet: `slop-cannon` reaches
                # `slop-broker` on `palace` over SSH
                slopCannon = aa.slop-cannon.untrusted;
                palace = aa.palace;
                untrustedToBroker = verdict: ''
                  ip saddr ${slopCannon.ipv4.address} ip daddr { ${palace.hi.ipv4.address}, ${palace.pub.ipv4.address} } tcp dport ssh ${verdict}
                  ip6 saddr ${slopCannon.ipv6.address} ip6 daddr ${palace.hi.ipv6.address} tcp dport ssh ${verdict}
                '';
              in
              ''
                table inet filter {
                  ${lib.my.c.as211024.nftAntiSpoof "wan"}

                  chain input {
                    ${lib.my.c.as211024.nftTrust}
                    iifname base meta l4proto { udp, tcp } th dport domain accept
                    iifname lan-core meta l4proto vrrp accept
                  }

                  chain routing-tcp {
                    # Every box with a public address
                    ${matchDaddr (map (as: as.pub) (lib.my.pubAssignments { inherit allAssignments; block = pubV4; })) "tcp dport ssh accept"}
                    ${matchDaddr aa.doorman.hi "tcp dport { http, https } accept"}

                    return
                  }
                  chain routing-udp {
                    return
                  }
                  chain filter-routing {
                    tcp flags & (fin|syn|rst|ack) == syn ct state new jump routing-tcp
                    meta l4proto udp ct state new jump routing-udp
                    return
                  }
                  # `untrusted` gets what the Internet gets: many devices trust anything on the LAN,
                  # so home is as open to it as `filter-routing`, port forwards and `forward`'s
                  # ICMP rules make it. Over the mesh the other routers don't trust it either
                  # (`as211024.trusted`), and apply their own rules for the Internet. Runs before
                  # `forward`, whose ICMP rules would otherwise reach non-public addresses.
                  chain untrusted-internal {
                    ct state established,related return
                    ${untrustedToBroker "return"}
                    ct status dnat return
                    jump filter-routing
                    ${lib.my.c.internalNets.nftReject}
                    meta l4proto { icmp, ipv6-icmp } return
                    ${matchDaddr { v6 = lib.my.c.colony.prefixes.home.v6; } "reject with icmpx admin-prohibited"}
                  }
                  chain filter-untrusted {
                    oifname { wan, mesh } accept
                    ${untrustedToBroker "accept"}
                    ct status dnat accept
                    jump filter-routing
                    reject with icmpx admin-prohibited
                  }

                  chain forward-early {
                    type filter hook forward priority -1; policy accept;

                    # MSS clamping to workaround IPv6 PMTUD being broken...
                    tcp flags syn tcp option maxseg size set rt mtu counter

                    # More Disney+ discrimination...
                    # TODO: This prefix could change (random AWS block)
                    ip6 daddr 2600:9000:2245::/48 drop

                    iifname lan-untrusted jump untrusted-internal
                  }
                  chain forward {
                    ${lib.my.c.as211024.nftTrust}
                    iifname lan-untrusted jump filter-untrusted
                    iifname { wan, mesh } oifname { lan-hi, lan-lo, lan-untrusted } jump filter-routing
                    oifname mesh accept
                  }
                  chain output { }
                }
                table inet nat {
                  chain prerouting {
                    ${matchDaddr {
                      v4 = elemAt routersPubV4 index;
                      v6 = assignments.mesh.ipv6.address;
                    } "meta l4proto { udp, tcp } th dport domain redirect to :5353"}
                  }
                  chain postrouting {
                    oifname wan masquerade
                  }
                }
              '';
            };
          };
        };
      };
  };
}
