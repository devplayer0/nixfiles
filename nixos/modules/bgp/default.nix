# BGP routing with BIRD, from structured options (`options.nix`):
# - `util.nix`: address families, session roles and helpers for writing BIRD config
# - `bird.nix`: the BIRD config
# - `irr.nix`: IRR prefix lists, fetched at runtime
# - `rpsl.nix`: our routing policy for the RIPE Database
{ lib, pkgs, config, ... }:
let
  inherit (lib)
    attrNames concatLists concatStringsSep filter filterAttrs mapAttrsToList mkDefault mkIf mkMerge
    optional optionals;

  cfg = config.my.bgp;
  util = import ./util.nix { inherit lib; };
  sessions = filterAttrs (_: s: s.enable) cfg.sessions;
  irrLists = import ./irr.nix { inherit lib pkgs cfg sessions util; };
  # iBGP sessions: one per family with each peer, for each family it has an address in
  ibgpSessions = optionals cfg.ibgp.enable (concatLists (mapAttrsToList
    (name: peer: map (family: { inherit name peer family; })
      (filter (family: peer.neighbor.${family} != null) util.families))
    cfg.ibgp.peers));

  bird = import ./bird.nix { inherit lib cfg sessions ibgpSessions irrLists util; };

  passwordSessions = filterAttrs (_: s: s.passwordFile != null) sessions;
  dummyPasswords = concatStringsSep "\n"
    (mapAttrsToList (name: _: "echo '\"dummy\"' > ${name}-password.conf") passwordSessions);

  # Stand-ins for the files BIRD includes from outside the store
  checkIncludes = ''
    ${dummyPasswords}
    mkdir -p irr
    ${irrLists.placeholders "irr"}
  '';

  # Generated config must parse with both BIRD 2 and BIRD 3
  checkWith = bird: pkgs.runCommand "bird-config-check-${bird.name}" { } ''
    cp ${config.environment.etc."bird/bird.conf".source} bird.conf
    ${checkIncludes}
    ${bird}/bin/bird -d -p -c bird.conf
    touch $out
  '';
in
{
  imports = [ ./options.nix ];

  config = mkIf cfg.enable {
    my.bgp.sessions = mkMerge (mapAttrsToList
      (name: n: lib.listToAttrs (map
        (address: lib.nameValuePair
          "${util.sessionKinds.${n.role or "peer"}}${util.short (util.familyOf address)}_${name}"
          (removeAttrs n [ "addresses" ] // { neighbor = address; }))
        n.addresses))
      cfg.neighbors);

    assertions = [
      {
        assertion = (cfg.routerId == null) != (cfg.routerIdFrom == null);
        message = "my.bgp needs exactly one of `routerId` and `routerIdFrom`";
      }
    ]
    ++ mapAttrsToList
      (prefix: s: {
        assertion = lib.count (x: x) [ (s.interface != null) (s.gateway != null) s.unreachable ] == 1;
        message = "my.bgp.statics.\"${prefix}\" needs exactly one of `interface`, `gateway` and `unreachable`";
      })
      cfg.statics
    ++ concatLists (mapAttrsToList
      (prefix: p: map
        (network: {
          assertion = lib.any (s: s.network == network) (lib.attrValues sessions);
          message = "my.bgp.prefixes.\"${prefix}\".announceTo has ${network}, which no session's `network` matches";
        })
        (optionals (p.announceTo != null) p.announceTo))
      cfg.prefixes)
    ++ map
      (prefix: {
        assertion = cfg.statics ? ${prefix};
        message = "my.bgp.prefixes.\"${prefix}\" has `ibgp`, which needs a route in my.bgp.statics";
      })
      (attrNames (filterAttrs (_: p: p.ibgp) cfg.prefixes))
    ++ map
      ({ name, family, ... }: {
        assertion = cfg.ibgp.localAddress.${family} != null;
        message = "my.bgp.ibgp.peers.${name} has a ${family} neighbor, which needs my.bgp.ibgp.localAddress.${family}";
      })
      ibgpSessions
    ++ mapAttrsToList
      (name: s: {
        assertion = s.asSet != null;
        message = "my.bgp.sessions.${name} needs an `asSet` for IRR filtering";
      })
      irrLists.sessions';

    environment.etc = mkMerge (mapAttrsToList
      (name: s: { "bird/${name}-password.conf".source = s.passwordFile; })
      passwordSessions
    ++ [ (mkIf irrLists.enabled { "bird/irr".source = irrLists.dir; }) ]);

    services.bird = {
      enable = true;
      inherit (cfg) package;
      preCheckConfig = checkIncludes;
      config = bird.text;
    };
    my.bgp = {
      # Stock BIRD's BMP stops partway through a full table
      package = mkIf cfg.bmp.enable (mkDefault pkgs.bird-bmp);
      bmp.sessions = bird.sessions;
    };

    system.checks = map checkWith [ pkgs.bird2 pkgs.bird3 ];

    # With a source address from another interface, ARP requests would otherwise ask from that
    # address, which shared LANs such as IXPs see as ARPing out of network
    boot.kernel.sysctl = mkIf (cfg.kernel.ipv4.sourceAddress != null) {
      "net.ipv4.conf.all.arp_announce" = mkDefault 2;
    };

    my.bgp.rpsl = import ./rpsl.nix { inherit lib sessions util; };

    services.treehouse-probe = mkIf cfg.bmp.probe.enable {
      enable = true;
      listen = [ "[${cfg.bmp.probe.address}]:${toString cfg.bmp.probe.port}" ];
      tokenFile = config.age.secrets."treehouse/probe-token.txt".path;
    };
    my.secrets.files = mkIf cfg.bmp.probe.enable { "treehouse/probe-token.txt" = { }; };

    my.firewall.extraRules = mkMerge [
      (mkIf cfg.bmp.probe.enable ''
        table inet filter {
          chain input {
            ip6 saddr ${cfg.bmp.station.address} tcp dport ${toString cfg.bmp.probe.port} accept
          }
        }
      '')
      (mkIf (ibgpSessions != [ ]) ''
        table inet filter {
          chain input {
            ${concatStringsSep "\n" (concatLists (mapAttrsToList
              (_: peer: map
                (rule: lib.my.nft.matchSaddr { v4 = peer.neighbor.ipv4; v6 = peer.neighbor.ipv6; }
                  "iifname ${peer.interface} ${rule} accept")
                ([ "tcp dport bgp" ] ++ optional cfg.ibgp.bfd.enable "udp dport 3784"))
              cfg.ibgp.peers))}
          }
        }
      '')
    ];

    systemd = mkIf irrLists.enabled {
      # BIRD doesn't wait for IRR servers: it starts with the last lists, or placeholders
      services.bird.serviceConfig.ExecStartPre = [
        "+${pkgs.writeShellScript "bird-irr-placeholders" ''
          mkdir -p ${irrLists.dir}
          ${irrLists.placeholders irrLists.dir}
        ''}"
      ];

      # Only the timer starts fetches: a oneshot wanted by `multi-user.target` would run on every
      # switch, and its reload could land in the middle of the switch's own BIRD reconfigure
      services.bird-irr = {
        description = "Fetch IRR prefix lists for BIRD";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" "bird.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe irrLists.fetch;
          StateDirectory = "bird-irr";
        };
      };
      timers.bird-irr = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "6h";
          RandomizedDelaySec = "30min";
        };
      };
    };
    my.tmproot.persistence.config.directories = mkIf irrLists.enabled [ irrLists.dir ];
  };
}
