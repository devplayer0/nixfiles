{ lib, config, systems, ... }:
let
  inherit (lib.my.c) pubDomain;
in
{
  my = {
    secrets.files = {
      # Pocket ID's database encryption key; it reads it through `LoadCredential`
      "middleman/pocket-id-encryption-key" = { };
      # Admin key for `pocket-id-sync`, which only works from inside (`vhosts.nix` strips it)
      "middleman/pocket-id-api-key" = { };
      # `OAUTH2_PROXY_CLIENT_SECRET` and `OAUTH2_PROXY_COOKIE_SECRET`
      "middleman/oauth2-proxy.env" = { };
      # `doorman`'s, for its client secret
      "doorman/oauth2-proxy.env" = { };
      # Client secrets shared with the boxes that run the apps
      "gitea/oidc-secret.txt" = { };
      "heimdall/grafana-oidc-secret.txt" = { };
      # Not deployed anywhere else: mailcow isn't NixOS, so it's pasted into its admin UI
      "mailcow/oidc-secret.txt" = { };
    };

    # Single sign-on for this box's vhosts with `sso.groups`
    sso = {
      enable = true;
      keyFile = config.age.secrets."middleman/oauth2-proxy.env".path;
    };

    pocket-id = {
      enable = true;
      apiKeyFile = config.age.secrets."middleman/pocket-id-api-key".path;

      groups = {
        admins.friendlyName = "Admins";
        # Friends who share the media library: Sonarr, Radarr and Transmission on `jackflix`
        media.friendlyName = "Media";
      };

      clients = {
        # oauth2-proxy (`my.sso`), which gates vhosts that have no sign-in of their own; a client
        # for each box, so each one's secrets only work for its own vhosts
        sso = {
          name = "nul.ie SSO";
          callbackURLs = config.my.sso.callbackURLs;
          pkce = true;
          # Each vhost then checks its own groups
          allowedGroups = config.my.sso.groups;
          extraSettings.skipConsent = true;
          secret = {
            file = config.age.secrets."middleman/oauth2-proxy.env".path;
            key = "OAUTH2_PROXY_CLIENT_SECRET";
          };
        };
        sso-home = {
          name = "nul.ie SSO (home)";
          callbackURLs = systems.doorman.configuration.config.my.sso.callbackURLs;
          pkce = true;
          allowedGroups = systems.doorman.configuration.config.my.sso.groups;
          extraSettings.skipConsent = true;
          secret = {
            file = config.age.secrets."doorman/oauth2-proxy.env".path;
            key = "OAUTH2_PROXY_CLIENT_SECRET";
          };
        };

        # Gitea's `id.nul.ie` login source (`git` VM)
        gitea = {
          name = "Gitea";
          callbackURLs = [ "https://git.${pubDomain}/user/oauth2/id.${pubDomain}/callback" ];
          launchURL = "https://git.${pubDomain}/";
          secret.file = config.age.secrets."gitea/oidc-secret.txt".path;
        };

        # Grafana (`heimdall` container)
        grafana = {
          name = "Grafana";
          callbackURLs = [ "https://graphs.${pubDomain}/login/generic_oauth" ];
          launchURL = "https://graphs.${pubDomain}/";
          pkce = true;
          allowedGroups = [ "admins" ];
          extraSettings.skipConsent = true;
          secret.file = config.age.secrets."heimdall/grafana-oidc-secret.txt".path;
        };

        # mailcow's Generic-OIDC identity provider (`mail` VM), for mailbox sign-in
        mailcow = {
          name = "mailcow";
          callbackURLs = [ "https://mail.${pubDomain}" "https://mail.${pubDomain}/" ];
          launchURL = "https://mail.${pubDomain}/";
          secret.file = config.age.secrets."mailcow/oidc-secret.txt".path;
        };
      };
    };
  };

  # oauth2-proxy talks to Pocket ID through the local nginx rather than out and back in
  networking.hosts = {
    "127.0.0.1" = [ "id.${pubDomain}" ];
    "::1" = [ "id.${pubDomain}" ];
  };

  services = {
    # Passkey-only OpenID Connect provider at `id.nul.ie`, published by nginx
    pocket-id = {
      settings = {
        APP_URL = "https://id.${pubDomain}";
        HOST = "127.0.0.1";
        PORT = 1411;
        TRUST_PROXY = true;
        ANALYTICS_DISABLED = true;
        OTEL_METRICS_EXPORTER = "prometheus";
        OTEL_EXPORTER_PROMETHEUS_HOST = "127.0.0.1";
        OTEL_EXPORTER_PROMETHEUS_PORT = 9464;
      };
      credentials.ENCRYPTION_KEY = config.age.secrets."middleman/pocket-id-encryption-key".path;
    };
  };

  systemd.services.oauth2-proxy = {
    wants = [ "pocket-id-sync.service" ];
    after = [ "pocket-id-sync.service" ];
  };
}
