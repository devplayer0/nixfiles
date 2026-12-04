{ c }:
let
  inherit (builtins) attrNames concatMap filter listToAttrs;
  inherit (c.as211024) aggregates;
in
rec {
  # Peer and route server networks from PeeringDB, by ASN (refreshed by `update-bgp-peers`)
  peeringdb = (builtins.fromTOML (builtins.readFile ./peeringdb.toml)).networks;

  # A BGP session for `my.bgp.sessions`
  session = role: asn: label: neighbor: { inherit role asn label neighbor; };
  upstream = session "upstream";
  peer = session "peer";
  routeServer = session "routeServer";

  # bgp.tools monitoring, which gives each router its own neighbor address
  bgptools = { neighbor, sourceAddress }: {
    label = "bgp.tools monitoring";
    role = "collector";
    asn = 212232;
    inherit neighbor sourceAddress;
    families = [ "ipv4" "ipv6" ];
    multihop = true;
  };

  # Statics for internal next hops that the edge routers route for over the `as211024` mesh
  # TODO: Replace with iBGP (#35)
  meshStatics = {
    ${aggregates.v6.internal}.interface = "as211024";
    ${aggregates.v6.home} = {
      gateway = c.home.vips.as211024.v6;
      install = true;
    };
  };

  # Statics to the other routers' own (`public`) addresses via their mesh addresses, as they're
  # inside aggregates that more than one router announces
  # TODO: Replace with iBGP (#35)
  routerStatics = allAssignments: self:
    let
      routers = filter
        (n: n != self && allAssignments.${n} ? public && allAssignments.${n} ? as211024)
        (attrNames allAssignments);
      routes = n: family: len:
        let a = allAssignments.${n}; in
        if a.public.${family}.address == null then [ ]
        else [{
          name = "${a.public.${family}.address}/${toString len}";
          value = {
            gateway = a.as211024.${family}.address;
            install = true;
          };
        }];
    in
    listToAttrs (concatMap (n: routes n "ipv4" 32 ++ routes n "ipv6" 128) routers);
}
