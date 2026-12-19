{ lib, ... }:
let
  inherit (lib) mkOption types;

  # A secret is kept on the box (see `apply.uc`) and referenced here by name.
  secret = types.submodule {
    options.secret = mkOption {
      type = types.strMatching "[A-Za-z0-9_-]+";
      description = "Name of the secret, a file under `/etc/nixfiles/secrets` on the box.";
    };
  };
  scalar = types.oneOf [ types.str types.int types.bool secret ];

  # `null` drops an option, so a box can remove one a shared module sets.
  section = types.attrsOf (types.nullOr (types.either scalar (types.listOf scalar)));
in
{
  options = {
    board = mkOption {
      type = types.str;
      description = ''
        The box's `board_name`. Applying refuses to run on any other board, so one box's
        configuration can't land on another.
      '';
    };

    hostname = mkOption {
      type = types.str;
      description = "The box's hostname, which applying also checks.";
    };

    sshTarget = mkOption {
      type = types.str;
      example = "root@192.168.64.30";
      description = "Where `openwrt-config` reaches the box over SSH, as `user@host`.";
    };

    rollbackTimeout = mkOption {
      type = types.ints.positive;
      # Room for an approver to approve the confirmation through `slop`, without a lease
      default = 300;
      description = ''
        Seconds after applying before the box restores its previous configuration, unless the
        change was confirmed over a new connection.
      '';
    };

    uci = mkOption {
      # <package>.<type>.<name> for named sections, <package>.<type> = [ ... ] for anonymous ones
      type = types.attrsOf (types.attrsOf (types.either (types.attrsOf section) (types.listOf section)));
      default = { };
      description = ''
        UCI configuration by package. Each package listed here replaces the box's
        `/etc/config/<package>` entirely; packages not listed are left alone.
      '';
    };

    files = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          text = mkOption { type = types.lines; };
          mode = mkOption {
            type = types.strMatching "[0-7]{3,4}";
            default = "0644";
          };
        };
      });
      default = { };
      description = "Other files to manage, by absolute path. They can't contain secrets.";
    };
  };
}
