{ lib, pkgs, config, allAssignments, ... }:
let
  inherit (builtins) attrValues concatMap filter head mapAttrs toJSON;
  inherit (lib) mkMerge mkDefault genAttrs flatten concatStringsSep concatMapStrings hasSuffix optional optionalAttrs splitString unique;
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.nginx) proxyHeaders;
  inherit (config.networking) domain;

  dualStackListen' = l: map (addr: l // { inherit addr; }) [ "0.0.0.0" "[::]" ];
  dualStackListen = ll: flatten (map dualStackListen' ll);

  mkWellKnown = type: content: pkgs.writeTextFile {
    name = "well-known-${type}";
    destination = "/${type}";
    text = content;
  };
  wellKnownRoot = pkgs.symlinkJoin {
    name = "http-wellknown";
    paths = [
      # For federation
      (mkWellKnown "matrix/server" (toJSON {
        "m.server" = "matrix.nul.ie:443";
      }))
      # For clients
      (mkWellKnown "matrix/client" (toJSON {
        "m.homeserver".base_url = "https://matrix.nul.ie";
      }))
    ];
  };

  wellKnown = {
    "/.well-known/" = {
      alias = "${wellKnownRoot}/";
      extraConfig = ''
        autoindex on;
        add_header Access-Control-Allow-Origin *;
      '';
    };
    "/.well-known/webfinger".return = "301 https://toot.nul.ie$request_uri";
    "/.well-known/nodeinfo".return = "301 https://toot.nul.ie$request_uri";
    "/.well-known/host-meta".return = "301 https://toot.nul.ie$request_uri";
    "/.well-known/atproto-did".return = "301 https://pds.nul.ie$request_uri";
  };

  geofeed =
  let
    inherit (lib.my.c.as211024) sites aggregates;
    netDomain = lib.my.c.as211024.domain;

    # Each router's own IPv4 address (its mesh assignment) in our own space, at the site
    # its name is in. IPv6 is located by /64 at most, and the mesh /64 spans every site.
    routers = unique (concatMap (a:
      optional (a.ipv4.address != null && net.cidr.contains a.ipv4.address aggregates.v4) {
        prefix = "${a.ipv4.address}/32";
        site = head (splitString "." a.domain);
      }
    ) (filter (a: hasSuffix ".${netDomain}" a.domain)
      (concatMap (as: optional (as ? mesh) as.mesh) (attrValues allAssignments))));

    line = e: with sites.${e.site}; "${e.prefix},${country},${region},${city},\n";
  in
  pkgs.writeText "geofeed.csv" (''
    # prefix,country,region,city,postal
  '' + concatMapStrings line (lib.my.c.as211024.geofeed ++ routers));

  # Social link-preview crawlers (matches copyparty's `og-ua`; Discordbot sends `Mozilla/5.0`)
  allowEmbedBots = {
    name = "allow-embed-bots";
    user_agent_regex = "(Discord|Twitter|Slack)bot";
    action = "ALLOW";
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
        locations = mkMerge [
          {
            "/".root = pkgs.linkFarm "nginx-root" [
              {
                name = "index.html";
                path = ./default.html;
              }
              {
                name = "cv.pdf";
                path = builtins.fetchurl {
                  url = "https://github.com/devplayer0/cvos/releases/download/v0.1.3/bootable.pdf";
                  sha256 = "018wh6ps19n7323fi44njzj9yd4wqslc90dykbwfyscv7bgxhlar";
                };
              }
              {
                name = "ssh.pub";
                path = lib.my.c.sshKeyFiles.me;
              }
            ];
          }
          wellKnown
        ];
        useACMEHost = pubDomain;
      };
      "localhost" = {
        forceSSL = false;
        onlySSL = false;
        locations = optionalAttrs (config.my.monitoring.enable && config.my.monitoring.exporters.nginxVts.enable) {
          "/status".extraConfig = ''
            access_log off;
            allow 127.0.0.1;
            allow ::1;
            deny all;

            vhost_traffic_status_display;
            vhost_traffic_status_display_format html;
          '';
        };
      };

      "graphs.${pubDomain}" = {
        locations = {
          "/" = {
            proxyPass = "http://heimdall-ctr.${domain}:3000";
            proxyWebsockets = true;
            extraConfig = proxyHeaders;
          };
          # Authenticated VictoriaMetrics remote-write ingest for remote boxes not on the mesh
          "= /vm/api/v1/write" = {
            proxyPass = "http://heimdall-ctr.${domain}:8428/api/v1/write";
            extraConfig = proxyHeaders;
          };
        };
        useACMEHost = pubDomain;
      };

      "pass.${pubDomain}" =
      let
        upstream = "http://vaultwarden-ctr.${domain}:8080";
      in
      {
        locations = {
          "/".proxyPass = upstream;
          "/notifications/hub" = {
            proxyPass = upstream;
            proxyWebsockets = true;
            extraConfig = proxyHeaders;
          };
          "/notifications/hub/negotiate".proxyPass = upstream;
        };
        useACMEHost = pubDomain;
      };

      "matrix.nul.ie" = {
        listen = dualStackListen [
          {
            port = 443;
            ssl = true;
          }
          {
            # Matrix federation
            port = 8448;
            ssl = true;
            extraParameters = [ "default_server" ];
          }
        ];
        locations = mkMerge [
          {
            "/".proxyPass = "http://chatterbox-ctr.${domain}:8008";
            "= /".return = "301 https://element.${pubDomain}";
          }
          wellKnown
        ];
        useACMEHost = pubDomain;
      };

      "element.${pubDomain}" =
      let
        headers = ''
          # TODO: why are these here?
          #add_header X-Frame-Options SAMEORIGIN;
          #add_header X-Content-Type-Options nosniff;
          #add_header X-XSS-Protection "1; mode=block";
          # This seems to break file downloads...
          #add_header Content-Security-Policy "frame-ancestors 'none'";
        '';
      in
      {
        extraConfig = ''
          ${headers}
        '';
        root = pkgs.element-web.override {
          # Currently it seems like single quotes aren't escaped like they should be...
          conf = {
            brand = "/dev/player0 Matrix";
            show_labs_settings = true;
            default_country_code = "IE";
            disable_guests = true;
            default_server_config = {
              "m.homeserver" = {
                base_url = "https://matrix.nul.ie";
                server_name = "nul.ie";
              };
            };
            room_directory.servers = [
              "nul.ie"
              "matrix.org"
            ];
          };
        };
        locations = mkMerge [
          { }
          (genAttrs [ "= /index.html" "= /version" "/config" ] (_: {
            extraConfig = ''
              # Gotta duplicate the headers...
              # https://github.com/yandex/gixy/blob/master/docs/en/plugins/addheaderredefinition.md
              ${headers}
              add_header Cache-Control "no-cache";
            '';
          }))
        ];
        useACMEHost = pubDomain;
      };

      "torrents.${pubDomain}" = {
        locations."/".proxyPass = "http://jackflix-ctr.${domain}:9091";
        useACMEHost = pubDomain;
        sso.groups = [ "admins" "media" ];
      };

      "jackett.${pubDomain}" = {
        locations."/".proxyPass = "http://jackflix-ctr.${domain}:9117";
        useACMEHost = pubDomain;
        sso.groups = [ "admins" ];
      };
      "radarr.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://jackflix-ctr.${domain}:7878";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
        sso.groups = [ "admins" "media" ];
      };
      "sonarr.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://jackflix-ctr.${domain}:8989";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
        sso.groups = [ "admins" "media" ];
      };
      # estuary's Routinator: only its web UI and the API the UI uses. The bulk exports,
      # metrics and logs are heavy for the router or not meant for the public.
      "rpki.${pubDomain}" =
        let
          routinator = {
            proxyPass = "http://${allAssignments.estuary.base.ipv4.address}:8323";
            extraConfig = proxyHeaders;
          };
        in
        {
          anubis.enable = true;
          locations = {
            "= /" = routinator;
            "/ui/" = routinator;
            "/api/v1/" = routinator;
            "/" = {
              return = "404";
              anubis.bypass = true;
            };
          };
          useACMEHost = pubDomain;
        };
      "gib.${pubDomain}" = {
        locations."/".proxyPass = "http://jackflix-ctr.${domain}:5055";
        useACMEHost = pubDomain;
      };

      "jackflix.${pubDomain}" =
      let
        upstream = "http://jackflix-ctr.${domain}:8096";
      in
      {
        extraConfig = ''
          # No `X-Frame-Options`: the webOS app loads the web client in a cross-origin iframe
          add_header X-XSS-Protection "1; mode=block";
          add_header X-Content-Type-Options "nosniff";
        '';
        locations = {
          "/".proxyPass = upstream;

          "= /".return = "302 https://$host/web/";
          "= /web/".proxyPass = "${upstream}/web/index.html";

          "/socket" = {
            proxyPass = upstream;
            proxyWebsockets = true;
            extraConfig = proxyHeaders;
          };
        };
        useACMEHost = pubDomain;
      };

      "toot.nul.ie" = {
        locations."/" = {
          proxyPass = "http://toot-ctr.${domain}:80";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
      };

      "pds.nul.ie" = {
        locations."/" = {
          proxyPass = "http://toot-ctr.${domain}:3000";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
      };

      "stuff.${pubDomain}" = {
        anubis = {
          enable = true;
          extraBots = [
            allowEmbedBots
            # On-the-fly directory archives can be expensive even from non-browser UAs.
            {
              name = "weigh-copyparty-archives";
              expression = ''"zip" in query || "tar" in query'';
              action = "WEIGH";
              weight.adjust = 10;
            }
          ];
        };
        locations."/" = {
          proxyPass = "http://jackflix-ctr.${domain}:3923";
        };
        useACMEHost = pubDomain;
      };
      "public.${pubDomain}" = {
        onlySSL = false;
        addSSL = true;
        serverAliases = [ "p.${pubDomain}" ];
        anubis = {
          enable = true;
          # Plain HTTP is kept enabled (`addSSL`), so browsers need a non-Secure cookie.
          settings.COOKIE_SECURE = false;
        };
        locations."/" = {
          root = "/mnt/media/public";
          extraConfig = ''
            fancyindex on;
            fancyindex_show_dotfiles on;
          '';
        };
        useACMEHost = pubDomain;
      };

      "mc-map.${pubDomain}" = {
        anubis.enable = true;
        locations."/".proxyPass = "http://simpcraft-oci.${domain}:8100";
        useACMEHost = pubDomain;
      };
      "mc-rail.${pubDomain}" = {
        anubis.enable = true;
        locations."/".proxyPass = "http://simpcraft-oci.${domain}:3876";
        useACMEHost = pubDomain;
      };

      "mc-map-kink.${pubDomain}" = {
        anubis.enable = true;
        locations."/".proxyPass = "http://kinkcraft-oci.${domain}:8100";
        useACMEHost = pubDomain;
      };

      "librespeed.${domain}" = {
        locations."/".proxyPass = "http://localhost:8989";
      };
      "speed.${pubDomain}" = {
        anubis = {
          enable = true;
          extraBots = [
            # Prevent bots from draining bandwidth via `/backend/garbage` without a browser UA.
            {
              name = "weigh-librespeed-backend";
              path_regex = "^/backend/";
              action = "WEIGH";
              weight.adjust = 10;
            }
          ];
        };
        locations."/".proxyPass = "http://localhost:8989";
        useACMEHost = pubDomain;
      };

      "id.${pubDomain}" =
      let
        # API keys (including `pocket-id-sync`'s admin key) only work from inside
        pocketIdHeaders = ''
          ${proxyHeaders}
          proxy_set_header X-API-Key "";
        '';
        pocketId = {
          proxyPass = "http://127.0.0.1:${toString config.services.pocket-id.settings.PORT}";
          extraConfig = pocketIdHeaders;
        };
      in
      {
        locations = {
          "/" = pocketId;
          # Creating the first admin account is only possible from inside
          "~ ^/(setup|api/signup/setup)$" = pocketId // {
            extraConfig = ''
              ${concatStringsSep "\n" (map (n: "allow ${n};") ([ "127.0.0.0/8" "::1" ] ++ (with lib.my.c.as211024.trusted; v4 ++ v6)))}
              deny all;
              ${pocketIdHeaders}
            '';
          };
        };
        useACMEHost = pubDomain;
      };

      "md.${pubDomain}" = {
        anubis = {
          enable = true;
          extraBots = [
            allowEmbedBots
            {
              name = "weigh-hedgedoc-exports";
              path_regex = "^/[^/]+/(download|pdf|slide)$";
              action = "WEIGH";
              weight.adjust = 10;
            }
          ];
        };
        locations."/" = {
          proxyPass = "http://object-ctr.${domain}:3000";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
      };
      "pb.${pubDomain}" = {
        anubis.enable = true;
        locations."/".proxyPass = "http://object-ctr.${domain}:8088";
        useACMEHost = pubDomain;
      };
      "photos.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://jackflix-ctr.${domain}:2342";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
      };

      "hass-john.${pubDomain}" = {
        locations."/" = {
          proxyPass = "http://john-valorant-tun.${domain}:8123";
          proxyWebsockets = true;
          extraConfig = proxyHeaders;
        };
        useACMEHost = pubDomain;
      };
    };

    object =
    let
      host = "object-ctr.${domain}";
      s3Upstream = "http://${host}:3900";
      extraConfig = ''
        chunked_transfer_encoding off;
        ignore_invalid_headers off;
      '';

      nixCacheableRegex = ''^\/(nar\/\S+\.nar.*|serve\/.+)$'';
      nixCacheHeaders = ''
        add_header Cache-Control $nix_cache_control;
        add_header Expires $nix_expires;

        brotli on;
        brotli_types application/x-nix-archive;
      '';
    in
    {
      "garage.${pubDomain}" = {
        locations = {
          "/" = {
            proxyPass = "http://${host}:3903";
            extraConfig = proxyHeaders;
          };
          "= /metrics".return = "404";
        };
        useACMEHost = pubDomain;
      };
      # Garage serves anonymous reads from `s3_web` (`:3902`), not `s3_api` (`:3900`). Route
      # unauthenticated GET/HEAD on the Mastodon bucket there; authenticated API requests still
      # go to `s3_api`.
      "mastodon.s3.${pubDomain}" = {
        inherit extraConfig;
        locations."/".extraConfig = ''
          set $s3_public 0;
          if ($request_method ~ ^(GET|HEAD)$) {
            set $s3_public 1;
          }
          if ($http_authorization != "") {
            set $s3_public 0;
          }
          if ($args ~* "(^|&)X-Amz-Signature=") {
            set $s3_public 0;
          }
          set $s3_port 3900;
          if ($s3_public = 1) {
            set $s3_port 3902;
          }
          set $s3_target "http://${host}:$s3_port";
          proxy_pass $s3_target;
        '';
        useACMEHost = pubDomain;
      };
      "s3.${pubDomain}" = {
        serverAliases = [ "*.s3.${pubDomain}" ];
        inherit extraConfig;
        locations = {
          "/".proxyPass = s3Upstream;
          "/gitea/packages/" = {
            proxyPass = s3Upstream;
            # HACK: Docker images need the MIME type to be correct for the manifest but Gitea
            # doesn't tell S3... By hiding the header we can use add_header to set Content-Type
            # (normally can't be set directly)
            extraConfig = ''
              proxy_hide_header Content-Type;
              add_header Content-Type $upstream_http_content_type always;
              if ($args ~ "response-content-disposition=.+filename%3D%22manifest\.json%22") {
                add_header Content-Type "application/vnd.docker.distribution.manifest.v2+json";
              }
            '';
          };
        };
        useACMEHost = pubDomain;
      };

      # The network's own site, with its geofeed; anything else goes to the looking glass
      "${lib.my.c.as211024.domain}" = {
        serverAliases = [ "www.${lib.my.c.as211024.domain}" ];
        useACMEHost = lib.my.c.as211024.domain;
        locations = {
          "/".return = "302 https://lg.${lib.my.c.as211024.domain}/";
          "= /geofeed.csv" = {
            alias = geofeed;
            extraConfig = ''
              default_type text/csv;
            '';
          };
        };
      };

      # The `treehouse` looking glass. The pages go through Anubis; the JSON API doesn't, for
      # scripts, but each client may only have a few requests to it at a time.
      "lg.${lib.my.c.as211024.domain}" =
        let
          treehouse = {
            proxyPass = "http://heimdall-ctr.${domain}:29184";
            extraConfig = proxyHeaders;
          };
        in
        {
          anubis.enable = true;
          locations = {
            "/" = treehouse;
            "/api/" = treehouse // {
              anubis.bypass = true;
              extraConfig = ''
                ${proxyHeaders}
                limit_conn lg_api 4;
              '';
            };
          };
          useACMEHost = lib.my.c.as211024.domain;
        };

      "nix-cache.${pubDomain}" = {
        locations = {
          "/" = {
            proxyPass = "http://${host}:5000";
          };
          "~ ${nixCacheableRegex}" = {
            proxyPass = "http://${host}:5000";
            extraConfig = nixCacheHeaders;
          };
          "~ \\.narinfo$" = {
            proxyPass = "http://${host}:5000";
            extraConfig = ''
              proxy_hide_header Cache-Control;
              add_header Cache-Control $nix_narinfo_cache_control always;
            '';
          };
        };
        useACMEHost = pubDomain;
      };
    };

    defaultsFor = mapAttrs (n: _: {
      onlySSL = mkDefault true;
      useACMEHost = mkDefault "${domain}";
      kTLS = mkDefault true;
      http2 = mkDefault true;
    });
  in
  mkMerge [
    hosts
    (defaultsFor hosts)

    object
    (defaultsFor object)
  ];
}
