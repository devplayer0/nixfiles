{ lib, config, ... }:
let
  inherit (lib) attrValues concatMap concatStringsSep filterAttrs mapAttrsToList mkIf mkMerge mkOption types unique;
  inherit (lib.my) mkOpt' mkBoolOpt';
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.nginx) proxyHeaders;

  cfg = config.my.sso;
  oauth2Proxy = cfg.httpAddress;
  metricsAddress = "127.0.0.1:44180";

  # Gate a vhost behind oauth2-proxy. The session cookie is host-only, so other `.nul.ie` sites
  # never see it; Pocket ID's own session makes signing in to the next gated vhost a redirect.
  vhostSubmodule = { config, ... }:
    let
      inherit (config.sso) groups;
    in
    {
      options.sso.groups = mkOpt' (types.listOf types.str) [ ] ''
        Pocket ID groups whose members may use this virtual host. Any groups put it behind
        single sign-on through oauth2-proxy (`my.sso`).
      '';

      config = mkIf (groups != [ ]) {
        locations = {
          "^~ /oauth2/" = {
            proxyPass = oauth2Proxy;
            extraConfig = ''
              auth_request off;
              ${proxyHeaders}
              # Where to return after signing in; on a 401 this is still the original request
              proxy_set_header X-Auth-Request-Redirect $request_uri;
            '';
          };
          # A literal `proxy_pass`: `proxyPass` sets `$nix_proxy_target`, which this subrequest
          # would overwrite for the main request too
          "= /oauth2/auth".extraConfig = ''
            proxy_pass ${oauth2Proxy}/oauth2/auth?allowed_groups=${concatStringsSep "," groups};
            internal;
            auth_request off;
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
            ${proxyHeaders}
          '';
        };
        # A location with its own `add_header` would drop the refreshed cookie
        extraConfig = ''
          auth_request /oauth2/auth;
          error_page 401 = /oauth2/start;

          # Pass on the session cookie when a check refreshes it
          auth_request_set $sso_cookie $upstream_http_set_cookie;
          add_header Set-Cookie $sso_cookie;
        '';
      };
    };

  gatedVhosts = filterAttrs (_: v: v.sso.groups != [ ]) config.services.nginx.virtualHosts;
in
{
  options = {
    my.sso = with types; {
      enable = mkBoolOpt' false
        "Whether to run oauth2-proxy against Pocket ID for nginx vhosts with `sso.groups`.";
      clientID = mkOpt' str "sso" "This box's Pocket ID client.";
      keyFile = mkOpt' (nullOr str) null ''
        Environment file with `OAUTH2_PROXY_CLIENT_SECRET` (for `clientID`) and
        `OAUTH2_PROXY_COOKIE_SECRET`, which signs sessions and so must not be shared with other
        boxes.
      '';
      httpAddress = mkOpt' str "http://127.0.0.1:4180" "Address oauth2-proxy listens on.";
      callbackURLs = mkOption {
        type = listOf str;
        readOnly = true;
        description = "Callback URLs of this box's gated vhosts, for its Pocket ID client.";
      };
      groups = mkOption {
        type = listOf str;
        readOnly = true;
        description = "Pocket ID groups any of this box's gated vhosts allow, for its Pocket ID client.";
      };
    };

    services.nginx.virtualHosts = mkOption {
      type = types.attrsOf (types.submodule vhostSubmodule);
    };
  };

  config = mkMerge [
    {
      my.sso.callbackURLs = mapAttrsToList (n: v:
        "https://${if v.serverName != null then v.serverName else n}/oauth2/callback") gatedVhosts;
      my.sso.groups = unique (concatMap (v: v.sso.groups) (attrValues gatedVhosts));

      assertions = [
        {
          assertion = gatedVhosts != { } -> cfg.enable;
          message = "nginx vhosts with `sso.groups` need `my.sso.enable`";
        }
      ];
    }

    (mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.keyFile != null;
          message = "`my.sso.enable` needs `my.sso.keyFile`";
        }
      ];

      services.oauth2-proxy = {
        enable = true;
        provider = "oidc";
        oidcIssuerUrl = "https://id.${pubDomain}";
        inherit (cfg) clientID;
        # On the vhost being signed in to
        redirectURL = "/oauth2/callback";
        inherit (cfg) keyFile;
        # `offline_access` for a refresh token, so sessions can be checked again without a passkey
        scope = "openid email profile groups offline_access";
        approvalPrompt = "auto";
        # Access is decided by Pocket ID group (`allowed_groups` in each vhost's auth request)
        email.domains = [ "*" ];

        inherit (cfg) httpAddress;
        reverseProxy = true;
        trustedProxyIP = [ "127.0.0.1" ];
        setXauthrequest = true;

        cookie = {
          # Host-only, so the cookie is only sent to the vhost it was issued for
          secure = true;
          # Sessions last a week, but Pocket ID checks the user (and their groups) every hour
          expire = "168h";
          refresh = "1h";
        };

        extraConfig = {
          code-challenge-method = "S256";
          skip-provider-button = true;
          # Pocket ID doesn't verify email addresses, and they aren't used for access here
          insecure-oidc-allow-unverified-email = true;
          metrics-address = metricsAddress;
        };
      };

      systemd.services.oauth2-proxy.after = [ "nginx.service" ];
    })

    (mkIf (cfg.enable && config.my.monitoring.enable && config.my.monitoring.exporters.nginxVts.enable) {
      my.monitoring.extraTargets = [
        {
          job = "oauth2-proxy";
          port = config.my.monitoring.exporters.nginxVts.port;
          path = "/oauth2-proxy";
          openFirewall = false;
        }
      ];

      services.nginx.virtualHosts."_monitoring_vts".locations."= /oauth2-proxy" = {
        proxyPass = "http://${metricsAddress}/metrics";
        extraConfig = "access_log off;";
      };
    })
  ];
}
