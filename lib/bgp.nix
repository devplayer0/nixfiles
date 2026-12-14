{ c }:
let
  inherit (c.as211024) aggregates;
in
rec {
  # Peer and route server networks from PeeringDB, by ASN (refreshed by `update-bgp-peers`)
  peeringdb = (builtins.fromTOML (builtins.readFile ./peeringdb.toml)).networks;

  # A session for `my.bgp.sessions` with a `neighbor` address, or for `my.bgp.neighbors` with a list
  # of `addresses`
  session = role: asn: label: at: { inherit role asn label; }
    // (if builtins.isList at then { addresses = at; } else { neighbor = at; });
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

  # Statics for internal next hops that the edge routers route for over the mesh
  # TODO: Replace with iBGP (#35)
  meshStatics = {
    ${aggregates.v6.internal}.interface = "mesh";
    ${aggregates.v6.home} = {
      gateway = c.home.vips.mesh.v6;
      install = true;
    };
  };
}
