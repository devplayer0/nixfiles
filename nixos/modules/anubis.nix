{ lib, pkgs, config, ... }:
let
  inherit (builtins) elem replaceStrings;
  inherit (lib)
    mkDefault mkIf mkMerge mkOption optional optionalAttrs
    filterAttrs mapAttrs' mapAttrsToList nameValuePair
    concatStringsSep recursiveUpdate types;
  inherit (lib.my) mkOpt' mkBoolOpt' duplicates;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.nginx) proxyHeaders;

  osConfig = config;
  cfg = config.my.anubis;
  jsonFormat = pkgs.formats.json { };

  defaultBaseBots = [
    { import = "(data)/bots/_deny-pathological.yaml"; }
    { import = "(data)/bots/aggressive-brazilian-scrapers.yaml"; }
    { import = "(data)/common/domain-fronting.yaml"; }
    { import = "(data)/meta/ai-block-aggressive.yaml"; }
    { import = "(data)/crawlers/xai.yaml"; }
    { import = "(data)/common/keep-internet-working.yaml"; }
  ];

  sanitizeInstanceName = name:
    if name == "_" then "default"
    else replaceStrings [ "." "_" "*" " " ] [ "-" "-" "wildcard" "-" ] name;

  locationSubmodule = { config, ... }: {
    options.anubis.bypass = mkBoolOpt' false
      "Whether this location bypasses Anubis (`auth_request off;`).";

    config = mkIf config.anubis.bypass {
      extraConfig = "auth_request off;";
    };
  };

  vhostSubmodule = { name, config, ... }:
    let
      acfg = config.anubis;
      socket = osConfig.services.anubis.instances.${acfg.instanceName}.settings.BIND;
      anubisPass = ''
        auth_request off;
        proxy_pass http://unix:${socket};
      '';
      defaultServerName = if config.serverName != null then config.serverName else name;
    in
    {
      options = {
        anubis = with types; {
          enable = mkBoolOpt' false
            "Whether to protect this virtual host with Anubis via nginx `auth_request`.";
          instanceName = mkOpt' str (sanitizeInstanceName name)
            "Name of the `services.anubis.instances.<name>` unit (defaults to a sanitized vhost name).";
          difficulty = mkOpt' int cfg.difficulty
            "Proof-of-work difficulty for this virtual host's single challenge threshold.";
          serveRobotsTxt = mkBoolOpt' true
            "Whether to serve Anubis's AI-disallowing `robots.txt` at `/robots.txt`.";
          challengeBrowsers = mkBoolOpt' true
            "Whether to weigh `Mozilla|Opera` User-Agents into the challenge threshold.";
          redirectDomains = mkOpt' (listOf str) ([ defaultServerName ] ++ config.serverAliases) ''
            Allowed `REDIRECT_DOMAINS` after solving a challenge (defaults to `serverName`
            and `serverAliases`).
          '';
          extraBots = mkOpt' (listOf jsonFormat.type) [ ] ''
            Per-vhost bot rules inserted after `my.anubis.baseBots` (and `my.anubis.extraBots`)
            and before the generic browser rule. Use `WEIGH` rather than `CHALLENGE` for heavy
            routes so every challenged route shares the single threshold and cookie.
          '';
          settings = mkOpt' (attrsOf (nullOr (oneOf [ str int bool ]))) { }
            "Per-vhost overrides for `services.anubis.instances.<name>.settings`.";
          policySettings = mkOpt' jsonFormat.type { }
            "Per-vhost overrides merged into `services.anubis.instances.<name>.policy.settings`.";
        };

        locations = mkOption {
          type = types.attrsOf (types.submodule locationSubmodule);
        };
      };

      config = mkIf acfg.enable {
        # Inherited by every location unless overridden (e.g. `anubis.bypass = true`).
        # A location defining its own `error_page` will not inherit `error_page 401`.
        extraConfig = ''
          auth_request /.within.website/x/cmd/anubis/api/check;
          error_page 401 = @anubis_challenge;
        '';

        locations = mkMerge [
          {
            # Literal `proxy_pass` (not `proxyPass`) so `proxyResolveWhileRunning` does not
            # overwrite `$nix_proxy_target` during the subrequest or mangle the Unix socket URI.
            # Extract the original query string from `$request_uri` (`$args` is empty in an
            # `auth_request` subrequest) so CEL `query` rules work in subrequest-auth mode.
            "= /.within.website/x/cmd/anubis/api/check".extraConfig = ''
              internal;
              auth_request off;
              set $anubis_query "";
              if ($request_uri ~* "\?(.+)$") {
                set $anubis_query "?$1";
              }
              proxy_pass http://unix:${socket}:/.within.website/x/cmd/anubis/api/check$anubis_query;
              proxy_pass_request_body off;
              proxy_set_header Content-Length "";
              ${proxyHeaders}
              proxy_set_header X-Original-Uri $request_uri;
              proxy_set_header X-Http-Version $server_protocol;
            '';

            "^~ /.within.website/".extraConfig = ''
              ${anubisPass}
              ${proxyHeaders}
              proxy_set_header X-Http-Version $server_protocol;
            '';

            # Proxy the original URI directly to Anubis so path-weighted rules evaluate the
            # real path without a redirect loop through `/.within.website/?redir=...`.
            "@anubis_challenge".extraConfig = ''
              internal;
              ${anubisPass}
              proxy_method GET;
              proxy_pass_request_body off;
              proxy_set_header Content-Length "";
              ${proxyHeaders}
              proxy_set_header X-Http-Version $server_protocol;
            '';
          }
          (mkIf acfg.serveRobotsTxt {
            "= /robots.txt".extraConfig = ''
              ${anubisPass}
              ${proxyHeaders}
            '';
          })
        ];
      };
    };

  enabledVhosts = filterAttrs (_: v: v.anubis.enable) osConfig.services.nginx.virtualHosts;
  instanceNames = mapAttrsToList (_: v: v.anubis.instanceName) enabledVhosts;
  duplicateInstances = duplicates instanceNames;
in
{
  options = {
    my.anubis = with types; {
      webmasterEmail = mkOpt' (nullOr str) "dev@${pubDomain}"
        "Contact email shown on Anubis error and rejection pages.";
      difficulty = mkOpt' int 4
        "Default proof-of-work difficulty for Anubis-protected nginx virtual hosts.";
      baseBots = mkOpt' (listOf jsonFormat.type) defaultBaseBots ''
        Bot rules prepended to every Anubis policy before per-vhost `extraBots` and the
        browser rule. Defaults to denying known pathological, AI and aggressive cloud scrapers,
        then allowing `keep-internet-working.yaml`.
      '';
      extraBots = mkOpt' (listOf jsonFormat.type) [ ]
        "Additional bot rules applied to every Anubis-protected nginx virtual host on this box.";
      extraSettings = mkOpt' (attrsOf (nullOr (oneOf [ str int bool ]))) { }
        "Extra `services.anubis.instances.<name>.settings` applied to every managed instance.";
    };

    services.nginx.virtualHosts = mkOption {
      type = types.attrsOf (types.submodule vhostSubmodule);
    };
  };

  config = mkIf (enabledVhosts != { }) {
    assertions =
      [
        {
          assertion = duplicateInstances == [ ];
          message = "Duplicate Anubis instance names across nginx virtualHosts: ${concatStringsSep ", " duplicateInstances}";
        }
      ]
      ++ mapAttrsToList (name: v: {
        assertion = !(v.locations ? "= /oauth2/auth");
        message = "nginx vhost '${name}' cannot enable both Anubis and oauth2-proxy SSO (both use nginx auth_request).";
      }) enabledVhosts
      ++ mapAttrsToList (name: v: {
        assertion = v.anubis.redirectDomains != [ ] && !(elem "_" v.anubis.redirectDomains);
        message = "nginx vhost '${name}' with Anubis enabled must set explicit anubis.redirectDomains.";
      }) enabledVhosts
      ++ mapAttrsToList (name: v: {
        assertion = (v.anubis.policySettings.status_codes.DENY or 403) != 200;
        message = "nginx vhost '${name}': Anubis auth_request requires policySettings.status_codes.DENY != 200.";
      }) enabledVhosts;

    users.users.nginx.extraGroups = [ osConfig.users.groups.anubis.name ];

    systemd.services.nginx.after = map (name: "anubis-${name}.service") instanceNames;

    services.anubis.instances = mapAttrs' (_: v:
      let
        acfg = v.anubis;
        # Put DENY rules first so known AI/cloud scrapers are rejected even on heavy
        # routes, then funnel all challenged routes through ONE single challenge
        # threshold: Anubis binds its cookie to the matching rule's hash and clears the
        # cookie on a mismatch, so multiple CHALLENGE rules on the same host cause open
        # tabs to wipe each other's cookies.
        bots =
          cfg.baseBots
          ++ cfg.extraBots
          ++ acfg.extraBots
          ++ optional acfg.challengeBrowsers {
            name = "generic-browser";
            user_agent_regex = "Mozilla|Opera";
            action = "WEIGH";
            weight.adjust = 10;
          };
      in
      nameValuePair acfg.instanceName {
        settings = mkMerge [
          {
            # A single space disables reverse proxying for subrequest-auth (`auth_request`) mode.
            TARGET = " ";
            REDIRECT_DOMAINS = concatStringsSep "," acfg.redirectDomains;
            SERVE_ROBOTS_TXT = acfg.serveRobotsTxt;
            WEBMASTER_EMAIL = cfg.webmasterEmail;
          }
          # Browsers reject `Partitioned` cookies without `Secure`, so drop it by default
          # when a vhost disables `COOKIE_SECURE` (e.g. for plain-HTTP access).
          (optionalAttrs (!(acfg.settings.COOKIE_SECURE or (cfg.extraSettings.COOKIE_SECURE or true))) {
            COOKIE_PARTITIONED = mkDefault false;
          })
          cfg.extraSettings
          acfg.settings
        ];

        policy = {
          useDefaultBotRules = false;
          extraBots = bots;
          settings = recursiveUpdate
            {
              dnsbl = false;
              # In `auth_request` mode nginx treats 2xx as allowed, so DENY must be 403.
              status_codes = {
                CHALLENGE = 200;
                DENY = 403;
              };
              store = {
                backend = "memory";
                parameters = { };
              };
              thresholds = [
                {
                  name = "minimal-suspicion";
                  expression = "weight <= 0";
                  action = "ALLOW";
                }
                {
                  name = "challenge";
                  expression = "weight > 0";
                  action = "CHALLENGE";
                  challenge = {
                    algorithm = "fast";
                    difficulty = acfg.difficulty;
                  };
                }
              ];
            }
            acfg.policySettings;
        };
      }
    ) enabledVhosts;
  };
}
