# heimdall

Central monitoring container running VictoriaMetrics, Grafana and `vmagent`, published as
`graphs.nul.ie` through [middleman](middleman.md).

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
and `britway` (over `mesh`).

## Persistence

VictoriaMetrics (`/var/lib/private/victoriametrics`), Grafana (`/var/lib/grafana`) and the
`vmagent` remote-write buffer (`/var/cache/private/vmagent`) are persisted through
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
- [`nixos/modules/monitoring/`](../../../../../nixos/modules/monitoring) — shared `my.monitoring` exporter and `vmagent` scraper module.
