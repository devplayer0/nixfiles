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

  # `my.bgp.ibgp` settings for router `name` on the L2 mesh: sessions with the other routers in
  # `c.as211024.ibgp` (less `exclude`), between `mesh` addresses, accepting only our own space
  meshIbgp = { name, allAssignments, exclude ? [ ] }:
    let
      addresses = r: {
        ipv4 = allAssignments.${r}.mesh.ipv4.address;
        ipv6 = allAssignments.${r}.mesh.ipv6.address;
      };
      peers = builtins.filter
        (r: r != name && !(builtins.elem r exclude) && allAssignments.${r} ? mesh)
        c.as211024.ibgp;
    in
    {
      peers = builtins.listToAttrs (map
        (r: { name = r; value = { neighbor = addresses r; interface = "mesh"; }; })
        peers);
      localAddress = addresses name;
      accept = {
        ipv4 = c.as211024.own.v4 ++ [ c.tailscale.prefix.v4 ];
        ipv6 = c.as211024.own.v6;
      };

      # Down in about 3 seconds: the mesh crosses the Internet, so a little jitter shouldn't flap
      # our announcements
      bfd = {
        enable = true;
        interval = 500;
        multiplier = 6;
      };
      # In case BFD isn't running at the other end
      holdTime = 30;
    };

  # Statics for the edge routers to announce externally: the internal /48, which holds the
  # routers' own addresses on the mesh
  meshStatics = {
    ${aggregates.v6.internal}.interface = "mesh";
  };
}
