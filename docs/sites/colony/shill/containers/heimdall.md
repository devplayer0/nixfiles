# heimdall

Central monitoring container running VictoriaMetrics, Grafana and `vmagent`, published as
`graphs.nul.ie` through [middleman](middleman.md), and the [`treehouse`](#looking-glass) looking
glass, published as `lg.as211024.net`.

- **Source:** [`shill/containers/heimdall/`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall)
- **Host:** NixOS container on [`shill`](../README.md)
- **nixpkgs:** `mine`

## Role

- **VictoriaMetrics** — single-node TSDB on `:8428` with one-year retention (`1y`), self-scraping
  every `15s` and HTTP Basic Auth (`metrics`, password from `heimdall/ingest-password.txt`).
- **Grafana** — web UI on `:3000`, published at `https://graphs.nul.ie` with native Pocket ID OIDC
  sign-in (`admins` group mapped to Grafana Admin). VictoriaMetrics is provisioned as the default
  datasource alongside two read-only dashboard folders: `Standard` (patched Grafana.com dashboards
  for node, VictoriaMetrics, `vmagent`, Podman, blackbox probes, BIRD, WireGuard, Kea, PowerDNS,
  SMART and IPMI) and `Custom` (tailored dashboards for the default landing `Infrastructure
  Overview`, LVM/SPDK/borgthin storage & backups, home router HA, `BGP & Routing`, `Mesh & Site
  Latency`, nginx VTS, PostgreSQL, Synapse, Gitea, Garage, Routinator, Pocket
  ID/Anubis/`oauth2-proxy`/Headscale/Paseo relay, and Home Assistant).
  `default_home_dashboard_path` points Grafana's landing view at `Custom/Infrastructure Overview`.
- **`vmagent` & `blackbox_exporter`** — enabled via `my.monitoring.scraper`; scrapes all `colony`
  boxes and service exporters derived from `systems` plus local Grafana, `vmagent`, and blackbox
  probes (public HTTPS/TLS, SMTP/IMAPS, colony DNS, `mesh` ICMP), writing to local
  VictoriaMetrics.

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this box: `heimdall`).

The firewall restricts `:3000` to `middleman` and `:8428` to `middleman` (for remote boxes pushing
through `https://graphs.nul.ie/vm/api/v1/write`), [`huginn`](../../../home/sfh/containers/huginn.md) (the `home` site scraper over `mesh`)
and `britway` (over `mesh`). [`treehouse`](#looking-glass)'s BMP port (`:1790`) is open to the
routers that feed it, and its HTTP port (`:29184`) to `middleman`.
The routers' probe agents (`:29185`) let only `heimdall` in.

## Looking glass

[`treehouse`](https://git.nul.ie/dev/treehouse) is a BGP looking glass. The routers stream their
sessions' routes to it over BMP, as received and as accepted, and it serves them from memory, so
queries never reach the routers.

- **Routers:** `estuary`, `britway`, `river` and `stream`, each with
  [`my.bgp.bmp`](../../../../networking.md#bgp) on.
- **Sessions:** each router's list comes from its `my.bgp.bmp.sessions`, in the order its BIRD
  configuration has them, with BIRD's descriptions.
- **Communities:** ours are labelled from
  [the list in `networking.md`](../../../../networking.md#bgp-communities), the well-known ones by
  `treehouse` itself, and other networks' from the NLNOG RING looking glass's lists.
- **RPKI:** routes are validated against `estuary`'s
  [Routinator](../../../estuary.md#rpki-validator) over RTR, as the routers validate theirs.
- **IRR:** sessions whose routes BIRD checks against IRR give `treehouse` their AS-set
  (`as_set` in `my.bgp.bmp.sessions`), and `treehouse` fetches the same prefix lists with
  `bgpq4` every 6 hours (`treehouse-irr.timer`).
- **AS names** come from RIPE's `asn.txt`, which covers every RIR. It and NLNOG's lists are
  downloaded every day (`treehouse-lists.timer`) into `/var/lib/treehouse`, and `treehouse` reads
  them again as soon as they change, without a restart. Until the first download, pages show no
  names.
- **Reaching it:** the routers connect to `heimdall`'s IPv6 address over the mesh, which
  `estuary` forwards like any other traffic from the mesh's trusted space. The routers' addresses
  (and the home routers' mesh VIPs) may connect to `:1790`.
- **Published:** `middleman` serves it at `https://lg.as211024.net` (a CNAME in the
  `as211024.net` zone on `estuary`); `as211024.net` and `www` redirect there. The pages go through [Anubis](middleman.md#anubis); the JSON
  API under `/api/` bypasses it for scripts, with a limit on each client's requests at a time.
- **Traceroute and ping** run on the routers, through each router's `treehouse-probe` agent
  ([`my.bgp.bmp.probe`](../../../../networking.md#bgp)), which listens on the router's `mesh`
  address. `treehouse` and the agents share a token, the `treehouse/probe-token.txt` secret.
  `middleman` passes the client's address in `X-Real-IP` for the limits on each client's probes.
- **History:** sessions going up and down, route counts and each route's changes are kept in
  SQLite in `/var/lib/treehouse`, for the history pages and the most changed routes.
- **Memory:** `services.treehouse.memoryMax` caps it. Past the cap it restarts, and the routers
  send their tables again. It keeps no routes on disk, only their history.

## Persistence

VictoriaMetrics (`/var/lib/private/victoriametrics`), Grafana (`/var/lib/grafana`), the
`vmagent` remote-write buffer (`/var/cache/private/vmagent`) and `treehouse`'s state
(`/var/lib/private/treehouse`) are persisted through
`my.tmproot.persistence` under `/persist` (bind-mounted from `shill`'s `/persist/containers/heimdall`).

## Adding monitoring and dashboards

When adding or changing a box or service:

1. **Metrics:** check whether [`my.monitoring`](../../../../../nixos/modules/monitoring/default.nix)
   already auto-enables an exporter for the service; otherwise declare `my.monitoring.extraTargets`
   (or a blackbox probe on `heimdall` / `huginn`) and ensure any non-local port is firewalled to the
   site's scraper.
2. **Dashboards:** prefer pinning a clean upstream dashboard in `dashboards.nix` (patched via
   `patch-dashboard.py`) if one works cleanly with NixOS labels; otherwise add or update a
   tailored dashboard in `custom-dashboards/` and update `overview.nix` if the service belongs
   in the landing summary. The overview answers whether anything is wrong and where, so add a
   health stat, an exceptions-table entry or an error rate there rather than raw activity or
   throughput graphs, which belong on the service's own dashboard. Both dashboard providers use `disableDeletion = false`, so removed
   dashboards are pruned automatically on deploy.

## Notable config files

- [`nixos/boxes/colony/vms/shill/containers/heimdall/default.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/default.nix) — container config, VictoriaMetrics, Grafana and OIDC wiring.
- [`nixos/boxes/colony/vms/shill/containers/heimdall/dashboards.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/dashboards.nix) — pinned Grafana.com dashboards (`Standard` folder), patched by `patch-dashboard.py`.
- [`nixos/boxes/colony/vms/shill/containers/heimdall/custom-dashboards/`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/custom-dashboards) — tailored dashboards (`Custom` folder) for the landing overview, routing, mesh latency, NixOS services, storage, backups, router HA, and home network gear / UPS / Frigate.
- [`nixos/boxes/colony/vms/shill/containers/heimdall/treehouse.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/treehouse.nix) — the looking glass's configuration.
- [`nixos/modules/monitoring/`](../../../../../nixos/modules/monitoring) — shared `my.monitoring` exporter and `vmagent` scraper module.
