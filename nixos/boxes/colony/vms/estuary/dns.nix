{ lib, pkgs, config, assignments, allAssignments, ... }:
let
  inherit (builtins) attrNames attrValues concatMap filter;
  inherit (lib) concatMapStringsSep concatStringsSep hasInfix hasSuffix head splitString unique;
  inherit (lib.my) net;
  inherit (lib.my.c.colony) prefixes custRouting;

  authZones = attrNames config.my.pdns.auth.bind.zones;
  publicNameservers = lib.my.dns.nsRecords lib.my.c.as211024.nameservers;

  # Sites with public or mesh addresses, each a subdomain of the network's own domain
  netDomain = lib.my.c.as211024.domain;
  netSites = unique (filter (hasSuffix ".${netDomain}")
    (concatMap (as: [ (as.public.domain or "") (as.as211024.domain or "") ]) (attrValues allAssignments)));
  # Interfaces in other networks' space (our upstreams' and the IXPs'), named in our own domain;
  # their reverse DNS is set with whoever owns the addresses
  ifaceName = iface: "${iface}.${assignments.internal.name}.${assignments.public.domain}.";
  addrRecord = name: addr: "${name} IN ${if hasInfix ":" addr then "AAAA" else "A"} ${addr}";
  ifaceRecords = iface:
    map (a: addrRecord (ifaceName iface) (head (splitString "/" a)))
      config.systemd.network.networks."85-${iface}".address;
  foreignRecords = concatStringsSep "\n" (
    map (addrRecord (ifaceName "wan")) [ assignments.internal.ipv4.address assignments.internal.ipv6.address ]
    ++ concatMap ifaceRecords [ "ifog-transit" "clue-ix" "frys-ix" "nl-ix" "fogixp" ]
  );
in
{
  config = {
    my = {
      secrets.files = {
        "estuary/pdns/auth.conf" = {
          owner = "pdns";
          group = "pdns";
        };
        "estuary/pdns/recursor.yml" = {
          owner = "pdns-recursor";
          group = "pdns-recursor";
        };

        "estuary/netdata/powerdns.conf" = {
          owner = "netdata";
          group = "netdata";
        };
        "estuary/netdata/powerdns_recursor.conf" = {
          owner = "netdata";
          group = "netdata";
        };
      };

      pdns.recursor = {
        enable = true;
        extraSettingsFile = config.age.secrets."estuary/pdns/recursor.yml".path;
      };
    };

    services = {
      netdata = {
        configDir = {
          "go.d/powerdns.conf" = config.age.secrets."estuary/netdata/powerdns.conf".path;
          "go.d/powerdns_recursor.conf" = config.age.secrets."estuary/netdata/powerdns_recursor.conf".path;
        };
      };

      pdns-recursor = {
        settings = {
          incoming = {
            listen = [
              "127.0.0.1" "::1"
              assignments.base.ipv4.address assignments.base.ipv6.address
            ];
            allow_from = [
              "127.0.0.0/8" "::1/128"
              prefixes.all.v4 prefixes.all.v6
            ] ++ (with lib.my.c.tailscale.prefix; [ v4 v6 ]);

            # DNS NOTIFY messages override TTL
            allow_notify_for = authZones;
            allow_notify_from = [ "127.0.0.0/8" "::1/128" ];
          };

          outgoing = {
            source_address = [
              assignments.internal.ipv4.address
              assignments.internal.ipv6.address
              assignments.base.ipv6.address
            ];
          };

          recursor = {
            forward_zones = map (z: {
              zone = z;
              forwarders = [ "127.0.0.1:5353" ];
            }) authZones;

            lua_dns_script = pkgs.writeText "pdns-script.lua" ''
              function preresolve(dq)
                if dq.qname:equal("nix-cache.nul.ie") then
                  dq:addAnswer(pdns.CNAME, "http.${config.networking.domain}.")
                  dq.rcode = 0
                  dq.followupFunction = "followCNAMERecords"
                  return true
                end

                return false
              end
            '';
          };

          webservice = {
            webserver = true;
            address = "::";
            allow_from = [ "127.0.0.1" "::1" ];
          };
        };
      };
    };

    # For rec_control
    environment.systemPackages = with pkgs; [
      pdns-recursor
    ];

    my.pdns.auth = {
      enable = true;
      extraSettingsFile = config.age.secrets."estuary/pdns/auth.conf".path;
      settings = {
        primary = true;
        secondary = true;
        # Pass changes to secondary zones on to HE straight away
        secondary-do-renotify = true;
        resolver = "127.0.0.1";
        expand-alias = true;
        # Secondaries (HE) don't know `ALIAS`, so transfer the addresses it resolves to instead
        outgoing-axfr-expand-alias = true;
        local-address = [
          "0.0.0.0:5353" "[::]:5353"
        ];
        also-notify = [ "127.0.0.1" ];
        allow-axfr-ips = [
          "127.0.0.0/8" "::1/128"
          "216.218.133.2" "2001:470:600::2"
        ]
        ++ lib.my.c.home.routersPubV4
        ++ lib.my.c.as211024.trusted.v4
        ++ lib.my.c.as211024.trusted.v6;
        enable-lua-records = true;
        #loglevel = 7;
        #log-dns-queries = true;
        #log-dns-details = true;

        api = true;
        webserver = true;
        webserver-address = "::";
        webserver-allow-from = [ "127.0.0.1" "::1" ];
      };

      bind = {
        file-records.sshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBSvcgbEesOgvKJLt3FLXPaLOcCIuOUYtZXXtEv6k4Yd";
      };

      bind.zones =
      let
        names = [ "internal" "base" "vms" "ctrs" "routing" ];
      in
      {
        "${config.networking.domain}" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            @ IN NS ns
            ns IN A ${assignments.public.ipv4.address}
            ns IN AAAA ${assignments.as211024.ipv6.address}
            ns2 IN ALIAS ${config.networking.fqdn}.

            @ IN ALIAS ${config.networking.fqdn}.

            http IN A ${assignments.internal.ipv4.address}
            http IN AAAA ${allAssignments.middleman.internal.ipv6.address}
            librespeed IN CNAME http.${config.networking.domain}.

            valheim IN A ${assignments.internal.ipv4.address}
            valheim IN AAAA ${allAssignments.valheim-oci.internal.ipv6.address}
            simpcraft IN A ${assignments.internal.ipv4.address}
            simpcraft IN AAAA ${allAssignments.simpcraft-oci.internal.ipv6.address}
            simpcraft-staging IN A ${assignments.internal.ipv4.address}
            simpcraft-staging IN AAAA ${allAssignments.simpcraft-staging-oci.internal.ipv6.address}
            enshrouded IN A ${assignments.internal.ipv4.address}
            kevcraft IN A ${assignments.internal.ipv4.address}
            kevcraft IN AAAA ${allAssignments.kevcraft-oci.internal.ipv6.address}
            kinkcraft IN A ${assignments.internal.ipv4.address}
            kinkcraft IN AAAA ${allAssignments.kinkcraft-oci.internal.ipv6.address}
            graeme IN A ${assignments.internal.ipv4.address}
            graeme IN AAAA ${allAssignments.graeme-oci.internal.ipv6.address}
            terraria IN A ${assignments.internal.ipv4.address}
            terraria IN AAAA ${allAssignments.gam.internal.ipv6.address}

            mail-vm IN A ${net.cidr.host 0 prefixes.mail.v4}
            mail-vm IN AAAA ${net.cidr.host 1 prefixes.mail.v6}

            darts-cust IN A ${net.cidr.host 0 prefixes.darts.v4}
            darts-cust IN AAAA ${net.cidr.host 1 prefixes.darts.v6}

            andrey-cust IN A ${allAssignments.kelder.estuary.ipv4.address or (net.cidr.host 0 prefixes.vip2)}

            jam-cust IN A ${net.cidr.host 0 prefixes.jam.v4}
            jam-fwd IN A ${allAssignments.shill.internal.ipv4.address}
            jam-cust IN AAAA ${net.cidr.host 1 prefixes.jam.v6}

            hillcrest-tun IN A ${net.cidr.host 2 prefixes.hillcrest.v4}
            john-valorant-tun IN A ${net.cidr.host 2 prefixes.john-valorant.v4}

            $TTL 3
            _acme-challenge IN LUA TXT @@FILE@@

            $TTL 60
            ${lib.my.dns.fwdRecords {
              inherit allAssignments names;
              domain = config.networking.domain;
            }}
          '';
        };
        "100.10.in-addr.arpa" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            @ IN NS ns.${config.networking.domain}.

            ${lib.my.dns.ptrRecords {
              inherit allAssignments names;
              domain = config.networking.domain;
              ndots = 2;
            }}
          '';
        };
        "157.11.145.in-addr.arpa" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            ${publicNameservers}

            ${lib.my.dns.ptrRecords {
              inherit allAssignments;
              names = [ "public" ];
              ndots = 1;
              select = a: net.cidr.contains a.ipv4.address lib.my.c.as211024.aggregates.v4;
            }}
          '';
        };
        "_acme-challenge.${netDomain}" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            @ IN NS ns.${config.networking.domain}.
            @ IN NS ns2.${config.networking.domain}.

            @ IN LUA TXT @@FILE@@
          '';
        };
        "${netDomain}" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            ${publicNameservers}

            @ IN MX 10 mail.nul.ie.
            @ IN TXT "v=spf1 mx a:mail.nul.ie -all"
            _dmarc IN TXT "v=DMARC1; p=reject; rua=mailto:admin@nul.ie; ruf=mailto:admin@nul.ie; adkim=s; aspf=s"
            dkim._domainkey IN TXT ( "v=DKIM1;k=rsa;t=s;s=email;p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAyWGlmkATLWM7ALC5I0/wPth5K9WdW+Gy7AJNj56my8mkdHYYhT34hSKGxb2SkZe8WMG5BBynGpyNX7frc90mts2wj0HDA7/C6R7cORHRA/iwoTZG1viwt74BJbrn9uBsfd09KBWGdE5vkqxq/gpYC9wRFbVqvY9XBem4RKiLTD5Ug68Z8svpZ7f"
              "aAADoSq9xXfrlZjll2O7IRdAGQ9gnJPzljgcVTkwUKoBMO7pG4KXANyqDzhDufjU4bF9XOxnu3938NM+Tt+fs8Bwoc7HMGPQLK+Ay2Wi1azuAOOKyOpd/ckxhXq2xGPnTW11gCsiXguLopg1b7/4kQXWNux6kFwIDAQAB" )

            @ IN ALIAS http.${config.networking.domain}.
            ; Only `estuary` can serve the `LUA` record for DNS-01, so it gets a zone of its own
            _acme-challenge IN NS ns.${config.networking.domain}.
            _acme-challenge IN NS ns2.${config.networking.domain}.

            ${foreignRecords}

            ${concatMapStringsSep "\n" (site: ''
              $ORIGIN ${site}.
              ${lib.my.dns.fwdRecords {
                inherit allAssignments;
                domain = site;
                names = [ "public" ];
              }}
              ; Mesh addresses are IPv6 only outside the mesh
              ${lib.my.dns.genRecords {
                inherit allAssignments;
                domain = site;
                names = [ "as211024" ];
                f = a: "${a.name} IN AAAA ${a.ipv6.address}";
              }}
            '') netSites}
          '';
        };
        "f.d.4.0.0.c.7.9.e.0.a.2.ip6.arpa" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            ${publicNameservers}

            ${lib.my.dns.ptr6Records {
              inherit allAssignments;
              names = [ "as211024" ];
              ndots = 20;
              select = a: a.ipv6.address != null && net.cidr.contains a.ipv6.address lib.my.c.as211024.aggregates.v6.internal;
            }}
          '';
        };
        # The home routers are the primaries, so HE can pull it from here like the other public zones
        "0.d.4.0.0.c.7.9.e.0.a.2.ip6.arpa" = {
          type = "slave";
          masters = map (r: allAssignments.${r}.as211024.ipv6.address) lib.my.c.home.routers;
        };
        "2.d.4.0.0.c.7.9.e.0.a.2.ip6.arpa" = {
          type = "master";
          text = ''
            $TTL 60
            @ IN SOA ns.${config.networking.domain}. dev.nul.ie. (
                @@SERIAL@@ ; serial
                3h ; refresh
                1h ; retry
                1w ; expire
                1h ; minimum
              )

            ${publicNameservers}

            1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.2 IN PTR mail.nul.ie.

            1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.1.0.0.2 IN PTR darts-cust.${config.networking.domain}.

            ${lib.my.dns.ptr6Records {
              inherit allAssignments names;
              domain = config.networking.domain;
              ndots = 20;
            }}
          '';
        };
      };
    };
  };
}
