# NixOS module options (`my.*`)

> **Generated** from the module option descriptions by `nix run .#update-docs-options`;
> CI keeps it current. The source of truth is the `mkOpt'` / `mkBoolOpt'` declarations in
> `nixos/modules/` — edit those, not this file. For what each module is *for*, see the
> [shared-modules overview](../architecture.md#shared-modules).

## `anubis` — [`nixos/modules/anubis.nix`](../../nixos/modules/anubis.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.anubis.baseBots` | list of (JSON value) | `[ { import = "(data)/bots/_deny-pathological.yaml"; } { import = "(data)/bots/aggressive-brazilian-scrapers.yaml"; } { import = "(data)/common/domain-fronting.yaml"; } { import = "(data)/meta/ai-block-aggressive.yaml"; } { import = "(data)/crawlers/xai.yaml"; } { import = "(data)/common/keep-internet-working.yaml"; } ]` | Bot rules prepended to every Anubis policy before per-vhost `extraBots` and the browser rule. Defaults to denying known pathological, AI and aggressive cloud scrapers, then allowing `keep-internet-working.yaml`. |
| `my.anubis.difficulty` | signed integer | `4` | Default proof-of-work difficulty for Anubis-protected nginx virtual hosts. |
| `my.anubis.extraBots` | list of (JSON value) | `[ ]` | Additional bot rules applied to every Anubis-protected nginx virtual host on this box. |
| `my.anubis.extraSettings` | attribute set of (null or string or signed integer or boolean) | `{ }` | Extra `services.anubis.instances.<name>.settings` applied to every managed instance. |
| `my.anubis.webmasterEmail` | null or string | `"dev@nul.ie"` | Contact email shown on Anubis error and rejection pages. |

## `options` — [`nixos/modules/bgp/options.nix`](../../nixos/modules/bgp/options.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.bgp.allowLocalAs` | boolean | `false` | Whether to keep routes with our own AS in the path from external sessions, rather than BIRD dropping them on arrival. The import filters still reject them, so they're only kept as filtered: they show how others route to our prefixes, in `show route filtered` and over BMP. |
| `my.bgp.asn` | unsigned integer, meaning >=0 | `211024` | Our AS number. |
| `my.bgp.bmp.enable` | boolean | `false` | Whether to send the routes BIRD's sessions receive, as received and as accepted, to a BMP station such as the `treehouse` looking glass. Routes as received need import tables, which sessions have when RPKI is on. BIRD needs a patch for a full table to arrive, so `package` defaults to `treehouse`'s `bird-bmp` (BIRD 3); `bird2-bmp` is BIRD 2's. |
| `my.bgp.bmp.probe.address` | string | `null` | The IPv6 address the agent listens on, which the station reaches. |
| `my.bgp.bmp.probe.enable` | boolean | `false` | Whether to run `treehouse`'s probe agent (`services.treehouse-probe`), which runs traceroute and ping from the router for the station, with the token in the `treehouse/probe-token.txt` secret. Only the station may reach it. |
| `my.bgp.bmp.probe.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `29185` | The agent's port. |
| `my.bgp.bmp.sessions` | list of (attribute set) | `[ ]` | The BGP sessions, in the order BIRD's configuration has them, as `treehouse`'s configuration lists a router's sessions (`name`, `neighbor`, `asn`, `description`, and `as_set` for those whose routes are checked against IRR). |
| `my.bgp.bmp.station.address` | string | `null` | The station's IP address. |
| `my.bgp.bmp.station.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `1790` | The station's port. |
| `my.bgp.bmp.systemName` | string | `"options-doc"` | The name BIRD gives the station, which identifies the router to it. |
| `my.bgp.bmp.txBufferLimit` | positive integer, meaning >0 | `64` | MB of backlog before BIRD gives up on the station. |
| `my.bgp.directInterfaces` | list of string | `[ ]` | Interfaces to import connected routes from. |
| `my.bgp.enable` | boolean | `false` | Whether to run BIRD as a BGP router. |
| `my.bgp.extraConfig` | strings concatenated with "\n" | `""` | Extra BIRD config. |
| `my.bgp.ibgp.accept.ipv4` | list of string | `[ ]` | Prefixes ipv4 routes from iBGP must fall within; anything else is rejected. |
| `my.bgp.ibgp.accept.ipv6` | list of string | `[ ]` | Prefixes ipv6 routes from iBGP must fall within; anything else is rejected. |
| `my.bgp.ibgp.bfd.enable` | boolean | `false` | Whether to use BFD (single hop) to tell much sooner when a peer is unreachable. Peers without it keep their sessions, just without BFD. |
| `my.bgp.ibgp.bfd.interval` | positive integer, meaning >0 | `300` | Milliseconds between BFD packets, each way. |
| `my.bgp.ibgp.bfd.multiplier` | positive integer, meaning >0 | `5` | Packets missed in a row before a peer is down. |
| `my.bgp.ibgp.enable` | boolean | `false` | Whether to run iBGP with our other routers. |
| `my.bgp.ibgp.holdTime` | null or (positive integer, meaning >0) | `null` | Seconds without a message before a session is declared down (keepalives go at a third of it), rather than BIRD's default of 240. |
| `my.bgp.ibgp.ignore` | list of string | `[ ]` | Prefixes (and anything within them) to reject from iBGP, for ones this router reaches some other way. |
| `my.bgp.ibgp.localAddress.ipv4` | null or string | `null` | Our ipv4 address for iBGP sessions. |
| `my.bgp.ibgp.localAddress.ipv6` | null or string | `null` | Our ipv6 address for iBGP sessions. |
| `my.bgp.ibgp.nextHop.ipv4` | null or string | `null` | Next hop to announce over iBGP for ipv4 routes, rather than our own address. |
| `my.bgp.ibgp.nextHop.ipv6` | null or string | `null` | Next hop to announce over iBGP for ipv6 routes, rather than our own address. |
| `my.bgp.ibgp.peers` | attribute set of (submodule) | `{ }` | Routers to run iBGP with, by name: one session per family each. `lib.my.bgp.meshIbgp` gives the settings for our L2 mesh. |
| `my.bgp.ibgp.peers.<name>.interface` | string | `null` | Interface the peer is directly connected on. |
| `my.bgp.ibgp.peers.<name>.neighbor.ipv4` | null or string | `null` | Peer's ipv4 address, for a session carrying ipv4 routes. |
| `my.bgp.ibgp.peers.<name>.neighbor.ipv6` | null or string | `null` | Peer's ipv6 address, for a session carrying ipv6 routes. |
| `my.bgp.kernel.ipv4.install.external` | boolean | `false` | Whether to install ipv4 routes learned from external sessions into the kernel's routing table. Static routes are installed by their own `install`. |
| `my.bgp.kernel.ipv4.install.ibgp` | boolean | `true` | Whether to install ipv4 routes learned over iBGP into the kernel's routing table. |
| `my.bgp.kernel.ipv4.sourceAddress` | null or string | `null` | Source address (`krt_prefsrc`) for routes from external sessions. |
| `my.bgp.kernel.ipv6.install.external` | boolean | `false` | Whether to install ipv6 routes learned from external sessions into the kernel's routing table. Static routes are installed by their own `install`. |
| `my.bgp.kernel.ipv6.install.ibgp` | boolean | `true` | Whether to install ipv6 routes learned over iBGP into the kernel's routing table. |
| `my.bgp.kernel.ipv6.sourceAddress` | null or string | `null` | Source address (`krt_prefsrc`) for routes from external sessions. |
| `my.bgp.neighbors` | attribute set of (open submodule of attribute set of anything) | `{ }` | Neighbors to run a session with at each of their `addresses`, by name. Each becomes a session in `sessions` named `<kind><4\|6>_<name>`, where the kind is `upstream`, `ixp` (for route servers) or `peer`. The other attributes are the sessions' options. |
| `my.bgp.neighbors.<name>.addresses` | list of string | `[ ]` | The neighbor's addresses, a session each. |
| `my.bgp.package` | package | `<derivation bird-3.4.0>` | BIRD package to run. |
| `my.bgp.peeringdb` | attribute set of (attribute set) | `{ "13335" = { as_set = "ARIN::AS13335:AS-CLOUDFLARE"; max_prefix = { ipv4 = 80000; ipv6 = 30000; }; name = "Cloudflare"; }; "212635" = { as_set = "RIPE::AS212635:AS-212635"; max_prefix = { ipv4 = 150; ipv6 = 750; }; name = "AS212635 Network"; }; "212855" = { as_set = "RIPE::AS212855:AS-LUJE"; max_prefix = { ipv4 = 10; ipv6 = 20; }; name = "LUJE.net"; }; "218511" = { as_set = "RIPE::AS218511:AS-CLUE-IX"; max_prefix = { ipv4 = 30000; ipv6 = 30000; }; name = "Clue-IX Route Server"; }; "32934" = { as_set = "RADB::AS-FACEBOOK"; max_prefix = { ipv4 = 100; ipv6 = 100; }; name = "Meta"; }; "34307" = { as_set = "AS-NL-IX-RS"; max_prefix = { ipv4 = 250000; ipv6 = 70000; }; name = "NL-ix Route Servers"; }; "47498" = { as_set = "AS-FOGIXP"; max_prefix = { ipv4 = 80000; ipv6 = 80000; }; name = "FogIXP Route Servers"; }; "56393" = { as_set = "AS-FRYS-IX-CONNECTED"; max_prefix = { ipv4 = 320000; ipv6 = 110000; }; name = "Frys-IX Route Servers"; }; "6939" = { as_set = "RADB::AS-HURRICANE RADB::AS-HURRICANEV6"; max_prefix = { ipv4 = 210000; ipv6 = 180000; }; name = "Hurricane Electric"; }; "714" = { as_set = "AS-APPLE"; max_prefix = { ipv4 = 10000; ipv6 = 1000; }; name = "Apple Inc."; }; }` | Network details from PeeringDB, by ASN, with `as_set` and `max_prefix.{ipv4,ipv6}` used as session defaults. |
| `my.bgp.prefixes` | attribute set of (submodule) | `{ }` | Our own prefixes, by CIDR, and where they're announced. They (and anything within them) are never accepted from outside. Ones with `announce` go out to external sessions, exactly as listed, when there's a route for them; ones with only `ibgp` are internal, announced to our other routers but nowhere else. |
| `my.bgp.prefixes.<name>.announce` | boolean | `true` | Whether to announce this prefix to external sessions. |
| `my.bgp.prefixes.<name>.announceTo` | null or (list of string) | `null` | Networks to announce this prefix to (matching sessions' `network`), rather than every external session. |
| `my.bgp.prefixes.<name>.ibgp` | boolean | `false` | Whether to announce this prefix to our other routers over iBGP. It needs a route in `statics`. |
| `my.bgp.routerId` | null or string | `null` | Router ID, an IPv4 address. Set this or `routerIdFrom`. |
| `my.bgp.routerIdFrom` | null or string | `null` | Interface whose address is used as the router ID. |
| `my.bgp.rpki.validators` | attribute set of (submodule) | `{ }` | RTR servers for route origin validation. When any are set, routes that fail validation are rejected on import. |
| `my.bgp.rpki.validators.<name>.address` | string | `null` | Validator's RTR address. |
| `my.bgp.rpki.validators.<name>.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `3323` | Validator's RTR port. |
| `my.bgp.sessions` | attribute set of (submodule) | `{ }` | BGP sessions, by BIRD protocol name. |
| `my.bgp.sessions.<name>.asSet` | null or string | `the network's value in `my.bgp.peeringdb`, for peers and route servers` | The neighbor's IRR AS-set, possibly prefixed with its registry (e.g. `RIPE::AS-FOO`). For peers and route servers, defaults to the network's PeeringDB value. |
| `my.bgp.sessions.<name>.asn` | unsigned integer, meaning >=0 | `null` | Neighbor's AS number. |
| `my.bgp.sessions.<name>.enable` | boolean | `true` | Whether to enable this session. |
| `my.bgp.sessions.<name>.extraConfig` | strings concatenated with "\n" | `""` | Extra BIRD config for the protocol. |
| `my.bgp.sessions.<name>.families` | list of (one of "ipv4", "ipv6") | `the neighbor address's family` | Address families the session carries. |
| `my.bgp.sessions.<name>.irr` | one of "enforce", "tag", "off" | ``enforce` for peers with an `asSet`, otherwise `off`` | How to use the prefix list built from the neighbor's `asSet`: reject routes outside it, tag them with `(asn, 3, 1)` and accept them, or ignore it. |
| `my.bgp.sessions.<name>.ixp` | null or string | `null` | IXP the session runs over, if any. |
| `my.bgp.sessions.<name>.label` | string | `"‹name›"` | Who the session is with, e.g. `LUJE.net`. The BIRD description adds the IXP and, for a single-family session, the address family. |
| `my.bgp.sessions.<name>.limitAction` | null or one of "warn", "block", "restart", "disable" | `null` | What to do when the session goes over `maxPrefix`, overriding the role's default. |
| `my.bgp.sessions.<name>.localAddress` | null or string | `null` | Local address for the session. |
| `my.bgp.sessions.<name>.localRole` | null or one of "provider", "rs_server", "rs_client", "customer", "peer" | `null` | BGP role (RFC 9234) we take on this session. |
| `my.bgp.sessions.<name>.maxPrefix.ipv4` | null or (positive integer, meaning >0) | `the network's value in `my.bgp.peeringdb`, for peers and route servers` | Maximum number of ipv4 routes to accept. For peers and route servers, defaults to the network's PeeringDB value plus a fifth; upstreams get the role's full-table limit. |
| `my.bgp.sessions.<name>.maxPrefix.ipv6` | null or (positive integer, meaning >0) | `the network's value in `my.bgp.peeringdb`, for peers and route servers` | Maximum number of ipv6 routes to accept. For peers and route servers, defaults to the network's PeeringDB value plus a fifth; upstreams get the role's full-table limit. |
| `my.bgp.sessions.<name>.multihop` | null or boolean or (positive integer, meaning >0) | `null` | `true` for a multihop session with the default TTL, a number to set the TTL, or `null` for a directly connected neighbor. |
| `my.bgp.sessions.<name>.neighbor` | string | `null` | Neighbor's address. |
| `my.bgp.sessions.<name>.neighborSpace` | list of string | `[ ]` | The neighbor's own address space (CIDRs). Routes within it are accepted at any prefix length and with private ASNs in the path, for a network's internal routes to its members. Bogon, own-prefix and RPKI checks still apply. |
| `my.bgp.sessions.<name>.network` | string | `the `label` without a trailing number, or `<ixp> route servers`` | Name of the neighbor's network, for our routing policy in the RIPE Database. |
| `my.bgp.sessions.<name>.passwordFile` | null or absolute path | `null` | File holding the MD5 password as a quoted BIRD string (e.g. `"secret"`). |
| `my.bgp.sessions.<name>.preference` | null or (unsigned integer, meaning >=0) | `null` | Local preference, overriding the role's default. |
| `my.bgp.sessions.<name>.publicAsn` | null or (unsigned integer, meaning >=0) | `null` | The neighbor's public ASN, for registry objects, when the session uses a private one. |
| `my.bgp.sessions.<name>.role` | one of "collector", "peer", "routeServer", "upstream" | `"peer"` | What the session is for. Sets the default import and export policy and local preference. |
| `my.bgp.sessions.<name>.sourceAddress` | null or string | `null` | Source address for the session's TCP connection. |
| `my.bgp.sessions.<name>.stripAsns` | list of (unsigned integer, meaning >=0) | `[ ]` | ASNs to remove from paths learned on this session before they're checked, for a neighbor that puts private ASNs of its own into every path. |
| `my.bgp.sessions.<name>.ttlSecurity` | boolean | `false` | Whether to use GTSM (RFC 5082). |
| `my.bgp.site` | null or (unsigned integer, meaning >=0) | `null` | Site number (from `lib.my.c.as211024.bgpSites`) for the `(asn, 2, site)` community marking prefixes originated here. When set, only prefixes carrying an origin community (from any site, as routes learned over iBGP keep theirs) are announced externally. |
| `my.bgp.statics` | attribute set of (submodule) | `{ }` | Static routes, by CIDR. |
| `my.bgp.statics.<name>.gateway` | null or string | `null` | Next hop to route the prefix via. |
| `my.bgp.statics.<name>.install` | boolean | `false` | Whether to install the route into the kernel's routing table. |
| `my.bgp.statics.<name>.interface` | null or string | `null` | Interface to route the prefix through. |
| `my.bgp.statics.<name>.unreachable` | boolean | `false` | Whether the route is unreachable, so traffic to addresses without a more specific route is dropped. |

## `borgthin` — [`nixos/modules/borgthin`](../../nixos/modules/borgthin)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.borgthin.enable` | boolean | `false` | Whether to enable borgthin jobs |
| `my.borgthin.jobs` | attribute set of (submodule) | `{ }` | borgthin jobs |
| `my.borgthin.jobs.<name>.archivePrefix` | string | `"${config.networking.hostName}-${name}-"` | Prefix to start new archives with |
| `my.borgthin.jobs.<name>.compression` | string | `"zstd,3"` | Compression options |
| `my.borgthin.jobs.<name>.dateFormat` | string | `"+%Y-%m-%dT%H:%M:%S"` | Format passed to the date command |
| `my.borgthin.jobs.<name>.environment` | attribute set of string | `{ }` | Extra environment variables to pass to borg |
| `my.borgthin.jobs.<name>.extraArgs` | list of string | `[ "--iec" ]` | Extra args to pass to all borg commands |
| `my.borgthin.jobs.<name>.extraCreateArgs` | list of string | `[ ]` | Extra args to pass to tcreate command |
| `my.borgthin.jobs.<name>.lvs` | list of string | `null` | Thin LVs to backup (vg/lv format) |
| `my.borgthin.jobs.<name>.passFile` | null or string | `null` | Path to file containing passphrase |
| `my.borgthin.jobs.<name>.prune.keep` | attribute set of (signed integer or string) | `{ }` | Borg pruning params |
| `my.borgthin.jobs.<name>.prune.pattern` | string | `"sh:${config.archivePrefix}*"` | Borg pattern to select archives for pruning |
| `my.borgthin.jobs.<name>.repo` | string | `null` | borg repository URL |
| `my.borgthin.jobs.<name>.timer.at` | string or list of string | `"5:00"` | systemd calendar time(s) to run backup at |
| `my.borgthin.jobs.<name>.timer.persistent` | boolean | `false` | Persistent systemd timer |
| `my.borgthin.lvmPackage` | package | `<derivation lvm2-2.03.41>` | Packge containing LVM tools |
| `my.borgthin.package` | package | `inputs.borgthin.packages.${system}.borgthin` | borgthin package |
| `my.borgthin.thinToolsPackage` | package | `<derivation thin-provisioning-tools-1.3.2>` | Package containing thin-provisioning-tools |

## `build` — [`nixos/modules/build.nix`](../../nixos/modules/build.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.build.allHardware` | boolean | `false` | Whether to enable a lot of firmware and kernel modules for a wide range of hardware.Only applies to some build targets. |
| `my.build.isDevVM` | boolean | `false` | Whether the system is a development VM. |
| `my.buildAs` | open submodule of lazy attribute set of unspecified value | `{ }` | Attribute set of derivations used to set up the system. |

## `common` — [`nixos/modules/common.nix`](../../nixos/modules/common.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.tmproot.persistence.config.users` | attribute set of (submodule) | `{ }` | A set of user submodules listing the files and directories to link to their respective user's home directories. Each attribute name should be the name of the user. For detailed usage, check the [documentation](https://github.com/nix-community/impermanence). |

## `containers` — [`nixos/modules/containers.nix`](../../nixos/modules/containers.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.containers.instances` | attribute set of (submodule) | `{ }` | Individual containers. |
| `my.containers.instances.<name>.autoStart` | boolean | `true` | Whether to start the container automatically at boot. |
| `my.containers.instances.<name>.bindMounts` | attribute set of (submodule) | `{ }` | An extra list of directories that is bound to the container. |
| `my.containers.instances.<name>.bindMounts.<name>.hostPath` | null or string | `"‹name›"` | Location of the host path to be mounted. |
| `my.containers.instances.<name>.bindMounts.<name>.mountPoint` | string | `"‹name›"` | Mount point on the container file system. |
| `my.containers.instances.<name>.bindMounts.<name>.readOnly` | boolean | `true` | Determine whether the mounted path will be accessed in read-only mode. |
| `my.containers.instances.<name>.containerSystem` | absolute path | `"/nix/var/nix/profiles/system"` | Path to NixOS system configuration from within container. |
| `my.containers.instances.<name>.hotReload` | boolean | `true` | Whether to apply new configuration by running `switch-to-configuration` instead of rebooting the container. |
| `my.containers.instances.<name>.networking.bridge` | null or string | `null` | Network bridge to connect to. |
| `my.containers.instances.<name>.networking.macVLAN` | null or string | `null` | Network interface to make MACVLAN interface from. |
| `my.containers.instances.<name>.system` | absolute path | `"/nix/var/nix/profiles/per-container/‹name›/system"` | Path to NixOS system configuration. |
| `my.containers.persistDir` | string | `"/persist/containers"` | Where to store container persistence data. |

## `deploy-rs` — [`nixos/modules/deploy-rs.nix`](../../nixos/modules/deploy-rs.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.deploy.authorizedKeys.keyFiles` | list of absolute path | `[ .keys/deploy.pub ]` | SSH public key files to add to the default deployment user. |
| `my.deploy.authorizedKeys.keys` | list of (optionally newline-terminated) single-line string | `[ ]` | SSH public keys to add to the default deployment user. |
| `my.deploy.enable` | boolean | `true` | Whether to expose deploy-rs configuration for this system. |
| `my.deploy.generate.containers.enable` | boolean | `true` | Whether to generate deploy-rs profiles for this system's containers. |
| `my.deploy.generate.containers.keepGenerations` | unsigned integer, meaning >=0 | `10` | Number of generations to keep when cleaning up old deployments (0 to disable deletion on deployment). |
| `my.deploy.generate.system.enable` | boolean | `true` | Whether to generate a deploy-rs profile for this system's config. |
| `my.deploy.generate.system.keepGenerations` | unsigned integer, meaning >=0 | `10` | Number of generations to keep when cleaning up old deployments (0 to disable deletion on deployment). |
| `my.deploy.generate.system.mode` | string | `"switch"` | switch-to-configuration mode. |
| `my.deploy.node` | submodule | `{ }` | deploy-rs node configuration. |
| `my.deploy.node.autoRollback` | null or boolean | `null` | Whether to roll back the profile if activation fails. |
| `my.deploy.node.confirmTimeout` | null or 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | Timeout for confirming activation succeeded. |
| `my.deploy.node.fastConnection` | null or boolean | `null` | Whether to copy the whole closure instead of using substitution. |
| `my.deploy.node.hostname` | string | `""` | Hostname deploy-rs will connect to. |
| `my.deploy.node.magicRollback` | null or boolean | `null` | Whether to roll back the profile if connectivity to the deployer is lost. |
| `my.deploy.node.profiles` | attribute set of (submodule) | `{ }` | Profiles to deploy. |
| `my.deploy.node.profiles.<name>.autoRollback` | null or boolean | `null` | Whether to roll back the profile if activation fails. |
| `my.deploy.node.profiles.<name>.confirmTimeout` | null or 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | Timeout for confirming activation succeeded. |
| `my.deploy.node.profiles.<name>.fastConnection` | null or boolean | `null` | Whether to copy the whole closure instead of using substitution. |
| `my.deploy.node.profiles.<name>.magicRollback` | null or boolean | `null` | Whether to roll back the profile if connectivity to the deployer is lost. |
| `my.deploy.node.profiles.<name>.path` | package | `""` | Derivation to build (should include activation script). |
| `my.deploy.node.profiles.<name>.profilePath` | null or string | `null` | Path to profile location |
| `my.deploy.node.profiles.<name>.sshOpts` | list of string | `[ ]` | Options deploy-rs will pass to ssh. Note: overriding at a lower level _merges_ options. |
| `my.deploy.node.profiles.<name>.sshUser` | null or string | `null` | Username deploy-rs will deploy with. |
| `my.deploy.node.profiles.<name>.sudo` | null or string | `null` | Command to elevate privileges with (used if the deployment user != profile user). |
| `my.deploy.node.profiles.<name>.tempPath` | null or string | `null` | Path that deploy-rs will use for temporary files. |
| `my.deploy.node.profiles.<name>.user` | null or string | `null` | Username deploy-rs will deploy with. |
| `my.deploy.node.profilesOrder` | null or (list of string) | `null` | Order to deploy profiles in (remainder will be deployed in arbitrary order). |
| `my.deploy.node.sshOpts` | list of string | `[ ]` | Options deploy-rs will pass to ssh. Note: overriding at a lower level _merges_ options. |
| `my.deploy.node.sshUser` | null or string | `null` | Username deploy-rs will deploy with. |
| `my.deploy.node.sudo` | null or string | `null` | Command to elevate privileges with (used if the deployment user != profile user). |
| `my.deploy.node.tempPath` | null or string | `null` | Path that deploy-rs will use for temporary files. |
| `my.deploy.node.user` | null or string | `null` | Username deploy-rs will deploy with. |
| `my.deploy.sshHostnames` | list of string | `[ ]` | Addresses for ssh-machine and slop-broker in order of preference, also on the deploy-rs node as `sshHostnames`. Defaults to the deploy-rs hostname. |

## `dynamic-motd` — [`nixos/modules/dynamic-motd.nix`](../../nixos/modules/dynamic-motd.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.dynamic-motd.enable` | boolean | `true` | Whether to enable the dynamic message of the day PAM module. |
| `my.dynamic-motd.script` | null or strings concatenated with "\n" | `null` | Script that generates message of the day. |
| `my.dynamic-motd.services` | list of string | `[ "login" "sshd" ]` | PAM services to enable the dynamic message of the day module for. |

## `firewall` — [`nixos/modules/firewall.nix`](../../nixos/modules/firewall.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.firewall.enable` | boolean | `true` | Whether to enable the nftables-based firewall. |
| `my.firewall.extraRules` | strings concatenated with "\n" | `""` | Arbitrary additional nftables rules. |
| `my.firewall.nat.enable` | boolean | `true` | Whether to enable IP forwarding and NAT. |
| `my.firewall.nat.externalInterface` | null or string | `null` | The name of the external network interface. |
| `my.firewall.nat.forwardPorts` | (list of (submodule)) or attribute set of list of (submodule) | `[ ]` | IPv4 port forwards |
| `my.firewall.tcp.allowed` | list of (16 bit unsigned integer; between 0 and 65535 (both inclusive) or string) | `[ ]` | TCP ports to open. |
| `my.firewall.trustedInterfaces` | list of string | `[ ]` | Traffic coming in from these interfaces will be accepted unconditionally. Traffic from the loopback (lo) interface will always be accepted. |
| `my.firewall.udp.allowTraceroute` | boolean | `true` | Whethor or not to add a rule to accept UDP traceroute packets. |
| `my.firewall.udp.allowed` | list of (16 bit unsigned integer; between 0 and 65535 (both inclusive) or string) | `[ ]` | UDP ports to open. |

## `gui` — [`nixos/modules/gui`](../../nixos/modules/gui)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.gui.enable` | boolean | `true` | Whether to enable GUI system options. |

## `l2mesh` — [`nixos/modules/l2mesh.nix`](../../nixos/modules/l2mesh.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.vpns.l2.pskFiles` | attribute set of string | `{ }` | PSK files for secured meshes. |

## `librespeed` — [`nixos/modules/librespeed`](../../nixos/modules/librespeed)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.librespeed.backend.enable` | boolean | `false` | Whether to enable librespeed backend. |
| `my.librespeed.backend.extraSettingsFile` | null or string | `null` | Extra settings file. |
| `my.librespeed.backend.settings` | attribute set of unspecified value | `{ }` | Backend settings. |
| `my.librespeed.frontend.servers` | list of attribute set of unspecified value | `{ }` | Server configs. |
| `my.librespeed.frontend.webroot` | package | — | Frontend webroot. |

## `monitoring` — [`nixos/modules/monitoring`](../../nixos/modules/monitoring)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.monitoring.enable` | boolean | `false` | Whether to export Prometheus metrics from this box. |
| `my.monitoring.exporters.anubis.enable` | boolean | `false` | Whether to proxy enabled Anubis Unix metrics sockets through `_monitoring_vts` for scraping. |
| `my.monitoring.exporters.bird.enable` | boolean | `false` | Whether to run `prometheus-bird-exporter`. |
| `my.monitoring.exporters.ipmi.enable` | boolean | `false` | Whether to run `prometheus-ipmi-exporter` against local `/dev/ipmi0`. |
| `my.monitoring.exporters.ipmi.excludeSensorIds` | list of (unsigned integer, meaning >=0) | `[ ]` | Numeric FreeIPMI sensor IDs to exclude from collection. |
| `my.monitoring.exporters.kea.enable` | boolean | `false` | Whether to run `prometheus-kea-exporter` against Kea DHCP4's control socket. |
| `my.monitoring.exporters.kea.socketPath` | string | `"/run/kea/kea-dhcp4.socket"` | Unix control socket path shared between Kea DHCP4 and `kea-exporter`. |
| `my.monitoring.exporters.lvm.enable` | boolean | `false` | Whether to run the LVM thin-pool and RAID textfile collector for `node_exporter`. |
| `my.monitoring.exporters.nginxVts.enable` | boolean | `false` | Whether to expose nginx VTS Prometheus metrics on a dedicated internal listener. |
| `my.monitoring.exporters.nginxVts.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `9913` | TCP port for the internal nginx VTS metrics listener. |
| `my.monitoring.exporters.node.enable` | boolean | `true` | Whether to run `prometheus-node-exporter`. |
| `my.monitoring.exporters.node.enabledCollectors` | list of string | `[ "systemd" "processes" "tcpstat" "ethtool" ]` | Extra `node_exporter` collectors to enable. |
| `my.monitoring.exporters.pdnsAuth.enable` | boolean | `false` | Whether to expose PowerDNS Authoritative `/metrics` to the site scraper. |
| `my.monitoring.exporters.pdnsAuth.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `8081` | PowerDNS Authoritative webserver TCP port. |
| `my.monitoring.exporters.pdnsRecursor.enable` | boolean | `false` | Whether to expose PowerDNS Recursor `/metrics` to the site scraper. |
| `my.monitoring.exporters.pdnsRecursor.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `8082` | PowerDNS Recursor webserver TCP port. |
| `my.monitoring.exporters.podman.enable` | boolean | `false` | Whether to run `prometheus-podman-exporter`. |
| `my.monitoring.exporters.postgres.enable` | boolean | `false` | Whether to run `prometheus-postgres-exporter`. |
| `my.monitoring.exporters.smartctl.devices` | list of string | `[ ]` | Explicit list of disk device paths to monitor (autodiscovered when empty). |
| `my.monitoring.exporters.smartctl.enable` | boolean | `false` | Whether to run `prometheus-smartctl-exporter`. |
| `my.monitoring.exporters.wireguard.enable` | boolean | `false` | Whether to run `prometheus-wireguard-exporter`. |
| `my.monitoring.extraTargets` | list of (submodule) | `[ ]` | Additional Prometheus targets exposed by this box. |
| `my.monitoring.extraTargets.*.address` | null or string | `null` | Override target host/IP (defaults to the box's `scrapeAddress`). |
| `my.monitoring.extraTargets.*.job` | string | `null` | Prometheus scrape job name. |
| `my.monitoring.extraTargets.*.labels` | attribute set of string | `{ }` | Extra Prometheus labels for this target. |
| `my.monitoring.extraTargets.*.openFirewall` | boolean | `true` | Whether to allow the site scraper through the firewall to `port`. |
| `my.monitoring.extraTargets.*.path` | string | `"/metrics"` | HTTP path for metrics. |
| `my.monitoring.extraTargets.*.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | TCP port to scrape. |
| `my.monitoring.extraTargets.*.scheme` | one of "http", "https" | `"http"` | HTTP scheme for scraping. |
| `my.monitoring.labels` | attribute set of string | `{ }` | Extra Prometheus labels attached to every target scraped from this box. |
| `my.monitoring.scrapeAddress` | string | `"127.0.0.1"` | Address the site's `vmagent` uses to scrape this box. |
| `my.monitoring.scraper.blackbox.enable` | boolean | `false` | Whether to run `prometheus-blackbox-exporter` locally on this scraper. |
| `my.monitoring.scraper.blackbox.modules` | attribute set of (attribute set) | `{ }` | Additional or overridden blackbox exporter probe modules merged with the built-in defaults. |
| `my.monitoring.scraper.blackbox.probes` | attribute set of (submodule) | `{ }` | Probe jobs scraped through local `blackbox_exporter`. |
| `my.monitoring.scraper.blackbox.probes.<name>.module` | string | `null` | Blackbox exporter module name for this probe job. |
| `my.monitoring.scraper.blackbox.probes.<name>.scrapeInterval` | null or string | `null` | Optional scrape interval override for this probe job. |
| `my.monitoring.scraper.blackbox.probes.<name>.targets` | list of (string or (submodule)) | `[ ]` | Targets to probe with this module (strings or `{ target; labels; }` entries). |
| `my.monitoring.scraper.credentials` | attribute set of absolute path | `{ }` | Credential files loaded into `vmagent` via systemd `LoadCredential` (available under `/run/credentials/vmagent.service/<name>`). |
| `my.monitoring.scraper.enable` | boolean | `false` | Whether this box runs `vmagent` to scrape its site (or itself on remote boxes) and remote-write to VictoriaMetrics. |
| `my.monitoring.scraper.extraScrapeConfigs` | list of (attribute set) | `[ ]` | Additional raw Prometheus `scrape_configs` entries merged into `vmagent`. |
| `my.monitoring.scraper.maxDiskUsage` | string | `"512MB"` | Maximum on-disk buffer size for `vmagent` when the remote-write target is unreachable. |
| `my.monitoring.scraper.remoteWriteUrl` | string | `"https://graphs.nul.ie/vm/api/v1/write"` | VictoriaMetrics remote-write endpoint URL. |
| `my.monitoring.scraper.scrapeInterval` | string | `"15s"` | Default `vmagent` scrape interval. |
| `my.monitoring.site` | one of "colony", "home", "remote" | `"remote"` | Site this box belongs to; determines which `vmagent` scrapes it. |
| `my.monitoring.targets` | list of (submodule) | `[ { address = null; job = "node"; labels = { }; openFirewall = true; path = "/metrics"; port = 9100; scheme = "http"; } ]` | Resolved list of Prometheus targets exposed by this box. |
| `my.monitoring.targets.*.address` | null or string | `null` | Override target host/IP (defaults to the box's `scrapeAddress`). |
| `my.monitoring.targets.*.job` | string | `null` | Prometheus scrape job name. |
| `my.monitoring.targets.*.labels` | attribute set of string | `{ }` | Extra Prometheus labels for this target. |
| `my.monitoring.targets.*.openFirewall` | boolean | `true` | Whether to allow the site scraper through the firewall to `port`. |
| `my.monitoring.targets.*.path` | string | `"/metrics"` | HTTP path for metrics. |
| `my.monitoring.targets.*.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | TCP port to scrape. |
| `my.monitoring.targets.*.scheme` | one of "http", "https" | `"http"` | HTTP scheme for scraping. |

## `netboot` — [`nixos/modules/netboot`](../../nixos/modules/netboot)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.netboot.client.configurationLimit` | unsigned integer, meaning >=0 | `10` | Max generations to show in boot menu. |
| `my.netboot.client.enable` | boolean | `false` | Whether network booting should be enabled. |
| `my.netboot.server.allowedPrefixes` | list of string | `null` | Prefixes clients should be allowed to connect from (NFS). |
| `my.netboot.server.enable` | boolean | `false` | Whether a netboot server should be enabled. |
| `my.netboot.server.host` | string | `config.networking.fqdn` | Hostname clients should connect to over HTTP / NFS. |
| `my.netboot.server.installer.storeSize` | string | `"16GiB"` | Total allowed writable size of store. |
| `my.netboot.server.instances` | list of string | `[ ]` | Systems to hold boot files for. |
| `my.netboot.server.ip` | string | `null` | IP clients should connect to via TFTP. |

## `network` — [`nixos/modules/network.nix`](../../nixos/modules/network.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.network.bbr` | boolean | `false` | Whether to use BBR congestion control for TCP connections this box sends. Unlike the default (CUBIC), BBR doesn't treat packet loss as congestion, so it keeps throughput up on lossy paths. It has no effect on traffic the box forwards. |

## `nvme` — [`nixos/modules/nvme`](../../nixos/modules/nvme)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.nvme.boot.address` | string | `null` | Address of NVMe-oF target. |
| `my.nvme.boot.nqn` | null or string | `null` | NQN to connect to on boot |
| `my.nvme.boot.tcpFallback` | boolean | `false` | Also connect over NVMe/TCP as a second multipath path, so the disk survives the RDMA device going away (e.g. `mlx5` on suspend). The target should mark TCP non-optimised. |
| `my.nvme.uuid` | null or string | `null` | NVMe host ID |

## `paseo-relay` — [`nixos/modules/paseo-relay.nix`](../../nixos/modules/paseo-relay.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.paseo-relay.enable` | boolean | `false` | Whether to enable the Paseo relay. |
| `my.paseo-relay.environment` | attribute set of (string or signed integer or boolean) | `{ }` | Extra `PASEO_RELAY_*` environment variables (see the relay's README). |
| `my.paseo-relay.host` | string | `"127.0.0.1"` | Address to listen on. |
| `my.paseo-relay.package` | package | `<derivation paseo-relay-0.1.0-unstable-2026-10-28>` | Paseo relay package. |
| `my.paseo-relay.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `4000` | Port to listen on (plain HTTP / WebSocket). |

## `pdns` — [`nixos/modules/pdns.nix`](../../nixos/modules/pdns.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.pdns.auth.bind.file-records.sshKey` | null or string | `null` | SSH public key for file record update user. |
| `my.pdns.auth.bind.options.also-notify` | list of string | `[ ]` | List of additional address to send DNS NOTIFY messages to. |
| `my.pdns.auth.bind.zones` | attribute set of (submodule) | `{ }` | BIND-style zones definitions. |
| `my.pdns.auth.bind.zones.<name>.also-notify` | list of string | `[ ]` | List of additional address to send DNS NOTIFY messages to. |
| `my.pdns.auth.bind.zones.<name>.masters` | list of string | `[ ]` | List of masters to retrieve data from (as slave). |
| `my.pdns.auth.bind.zones.<name>.path` | null or absolute path | `null` | Path to zone file (none for a slave zone, which is transferred). |
| `my.pdns.auth.bind.zones.<name>.template` | boolean | `true` | Whether to run the zone contents through a template for post-processing. |
| `my.pdns.auth.bind.zones.<name>.text` | null or strings concatenated with "\n" | `null` | Inline content of the zone file. |
| `my.pdns.auth.bind.zones.<name>.type` | one of "master", "slave", "native" | `"native"` | Zone type. |
| `my.pdns.auth.enable` | boolean | `false` | Whether to enable PowerDNS authoritative nameserver. |
| `my.pdns.auth.extraSettingsFile` | null or string | `null` | Path to extra settings (e.g. for secrets). |
| `my.pdns.auth.settings` | attribute set of (null or signed integer or string or boolean or absolute path or list of (signed integer or string or boolean or absolute path)) | `{ }` | Authoritative server settings. |
| `my.pdns.recursor.enable` | boolean | `false` | Whether to enable PowerDNS recursive nameserver. |
| `my.pdns.recursor.extraSettingsFile` | null or string | `null` | Path to extra settings (e.g. for secrets). |

## `pocket-id` — [`nixos/modules/pocket-id`](../../nixos/modules/pocket-id)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.pocket-id.apiKeyFile` | absolute path | `null` | File holding Pocket ID's static API key (at least 16 characters). |
| `my.pocket-id.clients` | attribute set of (submodule) | `{ }` | OIDC clients, by client ID. |
| `my.pocket-id.clients.<name>.allowedGroups` | list of string | `[ ]` | Pocket ID groups (by name) whose members may sign in; any user may when empty. |
| `my.pocket-id.clients.<name>.callbackURLs` | list of string | `[ ]` | Allowed redirect URLs after sign-in. |
| `my.pocket-id.clients.<name>.extraSettings` | attribute set of unspecified value | `{ }` | Extra fields of Pocket ID's client API object (e.g. `skipConsent`). |
| `my.pocket-id.clients.<name>.launchURL` | null or string | `null` | URL that Pocket ID's app list links to. |
| `my.pocket-id.clients.<name>.logoutCallbackURLs` | list of string | `[ ]` | Allowed redirect URLs after sign-out. |
| `my.pocket-id.clients.<name>.name` | string | `"‹name›"` | Name shown to users when they sign in. |
| `my.pocket-id.clients.<name>.pkce` | boolean | `false` | Whether to require PKCE. |
| `my.pocket-id.clients.<name>.public` | boolean | `false` | Whether this is a public client (no secret). |
| `my.pocket-id.clients.<name>.secret.file` | null or absolute path | `null` | File holding the client secret. |
| `my.pocket-id.clients.<name>.secret.key` | null or string | `null` | Read the secret from this key of an env file instead of the whole file. |
| `my.pocket-id.enable` | boolean | `false` | Whether to manage Pocket ID groups and OIDC clients declaratively. |
| `my.pocket-id.groups` | attribute set of (submodule) | `{ }` | User groups to create; membership is managed in Pocket ID. |
| `my.pocket-id.groups.<name>.friendlyName` | string | `"‹name›"` | Name shown in Pocket ID's UI. |

## `secrets` — [`nixos/modules/secrets.nix`](../../nixos/modules/secrets.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.secrets.files` | attribute set of unspecified value | `{ }` | Secrets to decrypt with agenix. |
| `my.secrets.key` | null or string | `null` | Public key that secrets for this system should be encrypted for. |
| `my.secrets.vmKeyPath` | string | `"/tmp/xchg/dev.key"` | Path to dev key when in a dev VM. |

## `server` — [`nixos/modules/server.nix`](../../nixos/modules/server.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.server.enable` | boolean | `false` | Whether to enable common configuration for servers. |

## `spdk` — [`nixos/modules/spdk`](../../nixos/modules/spdk)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.spdk.config.subsystems` | attribute set of list of (submodule) | `{ }` | Subsystem config / RPCs. |
| `my.spdk.config.subsystems.<name>.*.method` | string | `null` | RPC method name. |
| `my.spdk.config.subsystems.<name>.*.params` | attribute set of unspecified value | `{ }` | RPC params |
| `my.spdk.debug.ublkDisks` | list of string | `[ ]` | Bdevs `spdk-debug` exposes as `/dev/ublkb<n>`, numbered from 1, instead of serving the config. |
| `my.spdk.enable` | boolean | `false` | Whether to enable SPDK target. |
| `my.spdk.extraArgs` | string | `""` | Extra arguments to pass to spdk_tgt. |

## `sso` — [`nixos/modules/sso.nix`](../../nixos/modules/sso.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.sso.callbackURLs` | list of string | `[ ]` | Callback URLs of this box's gated vhosts, for its Pocket ID client. |
| `my.sso.clientID` | string | `"sso"` | This box's Pocket ID client. |
| `my.sso.enable` | boolean | `false` | Whether to run oauth2-proxy against Pocket ID for nginx vhosts with `sso.groups`. |
| `my.sso.groups` | list of string | `[ ]` | Pocket ID groups any of this box's gated vhosts allow, for its Pocket ID client. |
| `my.sso.httpAddress` | string | `"http://127.0.0.1:4180"` | Address oauth2-proxy listens on. |
| `my.sso.keyFile` | null or string | `null` | Environment file with `OAUTH2_PROXY_CLIENT_SECRET` (for `clientID`) and `OAUTH2_PROXY_COOKIE_SECRET`, which signs sessions and so must not be shared with other boxes. |

## `tmproot` — [`nixos/modules/tmproot.nix`](../../nixos/modules/tmproot.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.tmproot.enable` | boolean | `true` | Whether to enable tmproot. |
| `my.tmproot.persistence.config` | submodule | `{ }` | Persistence configuration |
| `my.tmproot.persistence.dir` | null or string | `"/persist"` | Path where persisted files are stored. |
| `my.tmproot.size` | string | `"2G"` | Size of tmpfs root |
| `my.tmproot.unsaved.ignore` | list of string | `[ ]` | Path prefixes to ignore if unsaved. |
| `my.tmproot.unsaved.showMotd` | boolean | `true` | Whether to show unsaved files with `dynamic-motd`. |

## `user` — [`nixos/modules/user.nix`](../../nixos/modules/user.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.user.config` | submodule | `{ }` | User definition (as `users.users.*`). |
| `my.user.enable` | boolean | `true` | Whether to create a primary user. |
| `my.user.homeConfig` | Home Manager module | `{ }` | Home configuration (as `home-manager.users.*`) |
| `my.user.passwordSecret` | null or string | `"user-passwd.txt"` | Name of user password secret. |
| `my.user.tmphome` | boolean | `true` | Whether to persist home directory files under tmproot |

## `vms` — [`nixos/modules/vms`](../../nixos/modules/vms)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.vms.instances.<name>.autoStart` | boolean | `true` | Whether to start the VM automatically at boot. |
| `my.vms.instances.<name>.boot` | string or (attribute set of unspecified value) convertible to it | `{ menu = "on"; splash-time = 5000; }` | Boot options. |
| `my.vms.instances.<name>.cleanShutdown.enabled` | boolean | `true` | Whether to attempt to cleanly shut down the guest. |
| `my.vms.instances.<name>.cleanShutdown.timeout` | unsigned integer, meaning >=0 | `30` | Clean shutdown timeout (in seconds). |
| `my.vms.instances.<name>.cpu` | string | `"host"` | QEMU CPU model. |
| `my.vms.instances.<name>.drives.*.backend` | string or (attribute set of unspecified value) convertible to it | `{ }` | Backend blockdev options. |
| `my.vms.instances.<name>.drives.*.format` | string or (attribute set of unspecified value) convertible to it | `{ }` | Format blockdev options. |
| `my.vms.instances.<name>.drives.*.formatBackendProp` | string | `"file"` | Property that references the backend blockdev. |
| `my.vms.instances.<name>.drives.*.frontend` | string | `"virtio-blk"` | Frontend device driver. |
| `my.vms.instances.<name>.drives.*.frontendOpts` | string or (attribute set of unspecified value) convertible to it | `{ }` | Frontend device options. |
| `my.vms.instances.<name>.drives.*.name` | string | `null` | Drive name. |
| `my.vms.instances.<name>.enableKVM` | boolean | `true` | Whether to enable KVM. |
| `my.vms.instances.<name>.enableUEFI` | boolean | `true` | Whether to enable UEFI. |
| `my.vms.instances.<name>.hostDevices` | attribute set of (submodule) | `{ }` | Host PCI devices to pass to the VM. |
| `my.vms.instances.<name>.hostDevices.<name>.bindVFIO` | boolean | `true` | Whether to automatically bind the device to vfio-pci. |
| `my.vms.instances.<name>.hostDevices.<name>.extraOptions` | string or (attribute set of unspecified value) convertible to it | `{ }` | Extra QEMU options for the vfio-pci QEMU device. |
| `my.vms.instances.<name>.hostDevices.<name>.hostBDF` | string | `null` | PCI BDF of host device. |
| `my.vms.instances.<name>.hostDevices.<name>.index` | unsigned integer, meaning >=0 | `null` | Index of device in guest (for root port chassis and slot). |
| `my.vms.instances.<name>.machine` | string | `"q35"` | QEMU machine type. |
| `my.vms.instances.<name>.memory` | unsigned integer, meaning >=0 | `1024` | Amount of RAM (mebibytes). |
| `my.vms.instances.<name>.networks.<name>.bridge` | null or string | `"‹name›"` | Network bridge to connect to (null to not attach to bridge). |
| `my.vms.instances.<name>.networks.<name>.extraOptions` | string or (attribute set of unspecified value) convertible to it | `{ }` | Extra QEMU options to set for the NIC. |
| `my.vms.instances.<name>.networks.<name>.ifname` | string | `"vm-‹name›"` | TAP device to create / use. |
| `my.vms.instances.<name>.networks.<name>.mac` | string | `null` | Guest MAC address. |
| `my.vms.instances.<name>.networks.<name>.model` | string | `"virtio-net"` | Device type for network interface. |
| `my.vms.instances.<name>.networks.<name>.tapFD` | null or (unsigned integer, meaning >=0) | `null` | FD to use to pass existing TAP device. |
| `my.vms.instances.<name>.networks.<name>.waitOnline` | boolean or string | `true` | Whether to wait for networkd to consider the bridge / existing TAP device online. Pass a string to set the OPERSTATE will wait for. |
| `my.vms.instances.<name>.ovmfPackage` | package | `<derivation OVMF-202611>` | OVMF package; migratable VMs need the same one on both hosts. |
| `my.vms.instances.<name>.qemuBin` | absolute path | `"/nix/store/ngz8f1f05cirvcpxyk3ygv5mk84c5csi-qemu-host-cpu-only-11.1.2/bin/qemu-kvm"` | Path to QEMU executable. |
| `my.vms.instances.<name>.qemuFlags` | list of string | `[ ]` | Additional flags to pass to QEMU. |
| `my.vms.instances.<name>.smp.cpus` | unsigned integer, meaning >=0 | `1` | Number of CPU cores. |
| `my.vms.instances.<name>.smp.threads` | unsigned integer, meaning >=0 | `1` | Number of threads per core. |
| `my.vms.instances.<name>.spice.enable` | boolean | `true` | Whether to enable SPICE. |
| `my.vms.instances.<name>.uuid` | string | `null` | QEMU machine UUID. |
| `my.vms.instances.<name>.vga` | string | `"virtio"` | VGA card type. |
| `my.vms.ovmfPackage` | package | `<derivation OVMF-202611>` | Default OVMF package for VMs. |

## `guard` — [`nixos/modules/vms/guard.nix`](../../nixos/modules/vms/guard.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.vms.instances` | attribute set of (submodule) | `{ }` | VM instances. |
| `my.vms.instances.<name>.networks` | attribute set of (submodule) | `{ }` | Networks to attach VM to. |
| `my.vms.instances.<name>.networks.<name>.guard` | boolean | `false` | Whether the bridge drops frames from the guest that carry VLAN tags or don't come from its own MAC, as a NIC does for an SR-IOV VF. |

## `migration` — [`nixos/modules/vms/migration.nix`](../../nixos/modules/vms/migration.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.vms.instances.<name>.migration.enable` | boolean | `false` | Whether the VM can live-migrate between this host and a peer with the same VM definition. Whichever host isn't running it may wait for it in QEMU's incoming mode; `vmctl migrate <vm>` pushes the running guest there. |
| `my.vms.instances.<name>.migration.hosts` | list of string | `[ ]` | The two systems (`system.name`) the VM migrates between, both of which define it. The first is its home, the only one that boots it afresh; elsewhere it only arrives by migration, and stopping it there migrates it home. |
| `my.vms.instances.<name>.migration.multifdChannels` | null or (positive integer, meaning >0) | `null` | Number of parallel TCP connections for migrations (QEMU's multifd), the same on both hosts; null for a single one. |
| `my.vms.instances.<name>.migration.network` | string | `"hi"` | Assignment whose IPv4 addresses the hosts migrate over. |
| `my.vms.instances.<name>.migration.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | TCP port for migrations, the same on both hosts. |
| `my.vms.instances.<name>.migration.preferAway` | boolean | `false` | Whether the guest should run on the peer whenever it's up. While the peer's standby waits, it asks home to send the guest over every minute (needs `my.vms.requestPort`), and home migrates it if it's running there. Stopping the VM on the peer keeps the guest home until the peer next starts it. |
| `my.vms.instances.<name>.networks.<name>.hostFDB` | null or string | `null` | Device to give the guest's MAC as a static FDB entry (`self`) while the guest runs on this host. A NIC's embedded switch otherwise keeps frames from its SR-IOV VFs to that MAC off the PF, where the bridge is. |
| `my.vms.requestPort` | null or 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `null` | TCP port on which this host answers its migration peers' requests about VMs (`vmctl serve`), such as `vmctl pull` asking for a guest; the same on both hosts. Null for none. |

## `nvme-of` — [`nixos/modules/vms/nvme-of.nix`](../../nixos/modules/vms/nvme-of.nix)

| Option | Type | Default | Description |
|---|---|---|---|
| `my.vms.instances.<name>.drives` | list of (submodule) | `[ ]` | Drives to attach to VM. |
| `my.vms.instances.<name>.drives.*.nvmeOF` | null or (submodule) | `null` | NVMe-oF namespace backing the drive. The host connects it as `<vm>-<drive>.service`, which the VM binds to, using `my.nvme.uuid` as its host ID. |
| `my.vms.instances.<name>.drives.*.nvmeOF.address` | string | `null` | Target address. |
| `my.vms.instances.<name>.drives.*.nvmeOF.device` | string | `null` | Block device the namespace appears as, e.g. under `/dev/disk/by-id`. |
| `my.vms.instances.<name>.drives.*.nvmeOF.nqn` | string | `null` | Subsystem NQN. |
| `my.vms.instances.<name>.drives.*.nvmeOF.port` | 16 bit unsigned integer; between 0 and 65535 (both inclusive) | `4420` | Target port. |
| `my.vms.instances.<name>.drives.*.nvmeOF.transport` | one of "rdma", "tcp" | `"rdma"` | NVMe-oF transport. |
