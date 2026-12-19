{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.nginx) baseHttpConfig;
  inherit (lib.my.c.home) domain prefixes vips vlanDns hiMTU;
in
{
  nixos.systems.doorman = { config, ... }: {
    system = "x86_64-linux";
    nixpkgs = "mine";
    rendered = config.configuration.config.my.asContainer;

    assignments = {
      hi = {
        name = "doorman-ctr";
        inherit domain;
        mtu = hiMTU;
        ipv4 = {
          address = net.cidr.host 105 prefixes.hi.v4;
          mask = 22;
          gateway = vips.hi.v4;
        };
        ipv6 = {
          iid = "::5:5";
          address = net.cidr.host (65536*5+5) prefixes.hi.v6;
        };
      };
    };

    configuration = { lib, pkgs, config, assignments, ... }:
    let
      inherit (lib) mkMerge;
      inherit (lib.my) networkdAssignment;
    in
    {
      imports = [ ./vhosts.nix ];

      config = {
        my = {
          deploy.enable = false;
          server.enable = true;
          network.bbr = true;

          secrets = {
            key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBm3hbPWysBlYL9t4kAH958YSNii/e4iYRz9lPTw/z+5";
            files = {
              # Tokens limited to editing (and reading) the `nul.ie` zone
              "doorman/cloudflare-credentials.conf" = {
                owner = "acme";
                group = "acme";
              };
              # `OAUTH2_PROXY_CLIENT_SECRET` and `OAUTH2_PROXY_COOKIE_SECRET`; `middleman` has it
              # too, for the client secret
              "doorman/oauth2-proxy.env" = { };
            };
          };

          firewall.tcp.allowed = [ "http" "https" ];

          # Against Pocket ID on `middleman`, which declares this box's client
          sso = {
            enable = true;
            clientID = "sso-home";
            keyFile = config.age.secrets."doorman/oauth2-proxy.env".path;
          };

          paseo-relay.enable = true;

          monitoring.extraTargets = [
            {
              job = "paseo-relay";
              port = config.my.monitoring.exporters.nginxVts.port;
              path = "/paseo-relay";
              openFirewall = false;
            }
          ];
        };

        networking = { inherit domain; };

        users.users.nginx.extraGroups = [ "acme" ];

        systemd.network.networks."80-container-host0" = mkMerge [
          (networkdAssignment "host0" assignments.hi)
          { networkConfig = vlanDns "hi"; }
        ];

        security.acme = {
          acceptTerms = true;
          defaults = {
            email = "dev@nul.ie";
            server = "https://acme-v02.api.letsencrypt.org/directory";
            reloadServices = [ "nginx" ];
            dnsResolver = "8.8.8.8";
          };

          certs."${pubDomain}" = {
            extraDomainNames = [
              "*.${pubDomain}"
              "*.slop.${pubDomain}"
              "*.sso.slop.${pubDomain}"
            ];
            dnsProvider = "cloudflare";
            environmentFile = config.age.secrets."doorman/cloudflare-credentials.conf".path;
          };
        };

        services.nginx = {
          enable = true;
          enableReload = true;

          recommendedTlsSettings = true;
          recommendedBrotliSettings = true;
          clientMaxBodySize = "0";
          serverTokens = true;
          # The routers' VIP, so upstreams resolve at request time rather than stopping nginx
          # from starting
          resolver = {
            addresses = [ vips.hi.v4 "[${vips.hi.v6}]" ];
            valid = "5s";
          };
          proxyResolveWhileRunning = true;
          workerProcesses = "auto";

          appendHttpConfig = ''
            ${baseHttpConfig}

            resolver_timeout 5s;
          '';

          virtualHosts."_monitoring_vts".locations."= /paseo-relay" = {
            proxyPass = "http://127.0.0.1:${toString config.my.paseo-relay.port}/metrics";
            extraConfig = "access_log off;";
          };
        };
      };
    };
  };
}
