{ lib, pkgs, config, ... }:
let
  inherit (builtins) mapAttrs;
  inherit (lib) mkMerge mkDefault;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.nginx) proxyHeaders;
  inherit (lib.my.c.home) domain;

  # Paseo's web app, which connects to daemons through the relay
  paseoWebUi = pkgs.runCommand "paseo-web-ui-${pkgs.paseo.version}" { } ''
    cp -r ${pkgs.paseo}/lib/paseo/packages/server/dist/server/web-ui "$out"
  '';

  # `slop-broker`'s previews on `palace`, with upgrades for dev servers' live reloading
  slopPreview = {
    locations."/" = {
      proxyPass = "http://hi.palace.${domain}:8096";
      proxyWebsockets = true;
      extraConfig = proxyHeaders;
    };
  };
in
{
  services.nginx.virtualHosts =
  let
    hosts = {
      "_" = {
        default = true;
        forceSSL = true;
        onlySSL = false;
        locations."/".return = "404";
      };

      "hass.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://hi.hass-ctr.${domain}:8123";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
      };

      "pront.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://stream-hi.${domain}:5000";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        locations."~* ^/webcam/(.*)" = {
          proxyPass = "http://stream-hi.${domain}:5050/$1$is_args$args";
          extraConfig = proxyHeaders;
        };
        sso.groups = [ "admins" ];
      };

      "paseo-relay.${pubDomain}" = {
        locations = {
          "/" = {
            proxyPass = "http://127.0.0.1:${toString config.my.paseo-relay.port}";
            proxyWebsockets = true;
            extraConfig = ''
              ${proxyHeaders}
              proxy_read_timeout 1h;
              proxy_send_timeout 1h;
            '';
          };
          "= /metrics".return = "404";
        };
      };
      "slop.${pubDomain}" = {
        root = paseoWebUi;
        extraConfig = ''
          gzip_static on;
          brotli_static on;
        '';
        locations = {
          "/".tryFiles = "$uri $uri/ /index.html";
          "= /index.html".extraConfig = ''
            add_header Cache-Control "no-store";
          '';
          "/_expo/".extraConfig = ''
            add_header Cache-Control "public, max-age=31536000, immutable";
          '';
        };
      };

      # `slop-broker`'s approvals web app, which handles sign-in itself
      "approve.slop.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://hi.palace.${domain}:8095";
          extraConfig = proxyHeaders;
        };
      };

      # `slop-broker`'s previews of agents' dev servers, which it finds by `Host`
      "*.slop.${pubDomain}" = slopPreview;
      # Previews with `--auth sso`
      "*.sso.slop.${pubDomain}" = slopPreview // {
        sso.groups = [ "admins" ];
      };
    };

    defaultsFor = mapAttrs (n: _: {
      onlySSL = mkDefault true;
      useACMEHost = mkDefault pubDomain;
      kTLS = mkDefault true;
      http2 = mkDefault true;
    });
  in
  mkMerge [
    hosts
    (defaultsFor hosts)
  ];
}
