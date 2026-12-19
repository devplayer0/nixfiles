# doorman

The home site's reverse proxy, the counterpart of colony's
[`middleman`](../../../colony/shill/containers/middleman.md) for public web services whose origin
is at home. Its ingress, DNS and certificates don't go through colony, so these services stay
reachable while colony is down.

- **Source:** [`sfh/containers/doorman/`](../../../../../nixos/boxes/home/palace/vms/sfh/containers/doorman)
  (`default.nix`, `vhosts.nix`)
- **Host:** NixOS container on [`sfh`](../README.md)
- **nixpkgs:** `mine`

## Role

- **nginx** terminates TLS for the vhosts below and proxies them to their boxes over `hi`. Its
  resolver is the routers' `hi` VIP, so upstreams resolve at request time.
- **ACME:** issues its own `nul.ie` certificate (`nul.ie`, `*.nul.ie`, `*.slop.nul.ie` and
  `*.sso.slop.nul.ie`) by DNS-01 through Cloudflare.
  - Its own tokens are in `doorman/cloudflare-credentials.conf`: one with DNS Edit and one with
    Zone Read, both limited to `nul.ie`.
  - The file sets `LEGO_DISABLE_CNAME_SUPPORT=true`. `_acme-challenge.slop.nul.ie` matches the
    `*.slop.nul.ie` CNAME, and lego would otherwise follow it out of the Cloudflare zone.
- **[Paseo relay](#paseo-relay)** and Paseo's web app, which only carry traffic for Paseo daemons
  at home.
- Not a deploy-rs target: deploy it as `sfh.container-doorman`.

### Ingress

- **IPv4:** `river` and `stream` forward `http` and `https` on `river`'s static Digiweb address
  (the first of `lib.my.c.home.routersPubV4`) to `doorman`, in `routing-common`.
  - Only `river`'s address: `doorman` replies through whichever router holds the `hi` VIP, so a
    forward on `stream`'s WAN would only work while `stream` is master.
  - `untrusted` clients, which use Cloudflare for DNS, come in through the forward too.
- **IPv6:** its `hi` address is public; the routers allow `http` and `https` to it. Home IPv6
  comes in through [`britway`](../../../../remote/britway.md), not colony.
- **DNS:** the public names are Cloudflare CNAMEs to `http.h.nul.ie`, which the home routers
  serve (in `routing-common/dns.nix`), with `doorman`'s IPv6 address.
  - Its `A` record is `river`'s address. The routers' recursors give their own clients
    `doorman`'s address instead, rewriting the answer in their Lua `postresolve` hook (which,
    unlike `preresolve`, sees names reached through a CNAME).
  - So LAN clients using the routers' DNS skip the forward. A forwarded connection from `hi`
    would get its reply straight from `doorman`, not through the router, and fail.

### SSO

Vhosts with `sso.groups` sign in through oauth2-proxy (the shared `my.sso` module) against
Pocket ID at `id.nul.ie`, as on [`middleman`](../../../colony/shill/containers/middleman.md#sso).

- Pocket ID stays on `middleman`, so signing in to these vhosts still needs colony. Vhosts that
  sign in on their own or not at all don't.
- It has its own Pocket ID client, `sso-home`, declared on `middleman` with callback URLs taken
  from the gated vhosts here, so deploy `middleman` after gating a new vhost.
- Its client and cookie secrets are in `doorman/oauth2-proxy.env`, separate from `middleman`'s:
  the cookie secret signs sessions, so a shared one would let either box forge sign-ins to the
  other's vhosts. `middleman` can decrypt it too, for the client secret; as the identity
  provider it can already sign anyone in.

### Paseo relay

[`paseo-relay`](https://github.com/getpaseo/paseo-relay) (the `my.paseo-relay` module, package
`pkgs/paseo-relay.nix`) relays end-to-end encrypted traffic between Paseo daemons and the Paseo
app, in place of Paseo's hosted relay.

- Single node with no Erlang distribution, listening on `127.0.0.1:4000` and published as
  `paseo-relay.nul.ie`. It keeps no state, so a restart only drops connections.
- The relay can't read or forge messages, so the vhost is open to the world. Its Prometheus
  `/metrics` is not exposed; `/health` and `/ready` are.
- `slop.nul.ie` serves Paseo's web app as static files, taken from the same patched Paseo package
  (our Jujutsu fork) as the daemon, so deploy it together with
  [`slop-cannon`](../../slop-cannon.md). Pairing links from our daemon point there, and the app
  connects through the relay, so nothing from `paseo.sh` is needed in the browser.

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this
box: `doorman`).

## Published vhosts

Defaults are `onlySSL`, kTLS and HTTP/2; plain HTTP redirects to HTTPS. "SSO" = gated behind
[oauth2-proxy](#sso).

| Host | Upstream | Notes |
| --- | --- | --- |
| `hass.nul.ie` | `hi.hass-ctr.h.nul.ie:8123` | [Home Assistant](hass.md); websockets. Its trusted proxies (set in its UI) must include `doorman` |
| `pront.nul.ie` | `stream-hi.h.nul.ie:5000` | OctoPrint on [`stream`](../../stream.md); `/webcam/` → `:5050`; **SSO** |
| `paseo-relay.nul.ie` | `localhost:4000` | Paseo relay; websockets with long timeouts; `/metrics` blocked |
| `slop.nul.ie` | static Paseo web app | falls back to `index.html`; precompressed files served as-is |
| `approve.slop.nul.ie` | `hi.palace.h.nul.ie:8095` | [`slop-broker`](../../../../slop-broker.md#approvals-web-app)'s approvals web app, which handles sign-in itself (Pocket ID) |
| `*.slop.nul.ie` | `hi.palace.h.nul.ie:8096` | [`slop-broker`](../../../../slop-broker.md#previews)'s previews of agents' dev servers, found by `Host`; websockets |
| `*.sso.slop.nul.ie` | `hi.palace.h.nul.ie:8096` | the same, for previews with `--auth sso`; **SSO** |

## Notable config files

- [`nixos/boxes/home/palace/vms/sfh/containers/doorman/default.nix`](../../../../../nixos/boxes/home/palace/vms/sfh/containers/doorman/default.nix) — container definition: nginx, ACME, SSO, Paseo relay
- [`nixos/boxes/home/palace/vms/sfh/containers/doorman/vhosts.nix`](../../../../../nixos/boxes/home/palace/vms/sfh/containers/doorman/vhosts.nix) — virtual hosts
- [`nixos/modules/sso.nix`](../../../../../nixos/modules/sso.nix) — oauth2-proxy and the `sso.groups` vhost option, shared with `middleman`
- [`nixos/boxes/home/routing-common/default.nix`](../../../../../nixos/boxes/home/routing-common/default.nix) — the routers' port forwards and firewall rules for it
