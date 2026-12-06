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
  datasource alongside a read-only `Standard` folder of pinned Grafana.com dashboards (node,
  VictoriaMetrics, `vmagent`, PostgreSQL, nginx VTS, Synapse, Podman, Gitea, blackbox probes,
  BIRD, WireGuard, Kea, PowerDNS, SMART and IPMI).
- **`vmagent` & `blackbox_exporter`** — enabled via `my.monitoring.scraper`; scrapes all `colony`
  boxes and service exporters derived from `systems` plus local Grafana, `vmagent`, and blackbox
  probes (public HTTPS/TLS, SMTP/IMAPS, colony DNS, `as211024` mesh ICMP), writing to local
  VictoriaMetrics.

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this box: `heimdall`).

The firewall restricts `:3000` to `middleman` and `:8428` to `middleman` (for remote boxes pushing
through `https://graphs.nul.ie/vm/api/v1/write`), `sfh` (the `home` site scraper over `as211024`)
and `britway` (over `as211024`).

## Persistence

VictoriaMetrics (`/var/lib/private/victoriametrics`), Grafana (`/var/lib/grafana`) and the
`vmagent` remote-write buffer (`/var/cache/private/vmagent`) are persisted through
`my.tmproot.persistence` under `/persist` (bind-mounted from `shill`'s `/persist/containers/heimdall`).

## Notable config files

- [`nixos/boxes/colony/vms/shill/containers/heimdall/default.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/default.nix) — container config, VictoriaMetrics, Grafana and OIDC wiring.
- [`nixos/boxes/colony/vms/shill/containers/heimdall/dashboards.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/heimdall/dashboards.nix) — pinned Grafana.com dashboards for the `Standard` folder.
- [`nixos/modules/monitoring/`](../../../../../nixos/modules/monitoring) — shared `my.monitoring` exporter and `vmagent` scraper module.
