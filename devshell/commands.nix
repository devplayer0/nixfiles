{ pkgs, ... }:
let
  homeFlake = "$HOME/.config/home-manager/flake.nix";
  devKey = ".keys/dev.key";
  sshMachine = pkgs.writeShellApplication {
    name = "ssh-machine";
    runtimeInputs = with pkgs; [ git jujutsu netcat-openbsd openssh ];
    text = ''exec ${pkgs.python3.interpreter} ${./ssh-machine.py} "$@"'';
  };
in
{
  commands = [
    {
      name = "repl";
      category = "utilities";
      help = "Open a `nix repl` with this flake";
      command = "nix repl .#";
    }
    {
      name = "home-link";
      category = "utilities";
      help = "Install link to flake.nix for home-manager to use";
      command =
        ''
          [ -e "${homeFlake}" ] && echo "${homeFlake} already exists" && exit 1

          mkdir -p "$(dirname "${homeFlake}")"
          ln -sf "$(pwd)/flake.nix" "${homeFlake}"
          echo "Installed link to $(pwd)/flake.nix at ${homeFlake}"
        '';
    }
    {
      name = "home-unlink";
      category = "utilities";
      help = "Remove home-manager flake.nix link";
      command = "rm -f ${homeFlake}";
    }
    {
      name = "slop";
      category = "utilities";
      help = "Ask slop-broker for privileged operations (`slop guide`); uses `.keys/slop-request.key` if present";
      # Built from this checkout, so it matches the branch. Without a key it uses `SLOP_BROKER`,
      # `~/.config/slop/config.toml` or vsock, as the installed client does.
      command = ''
        key="$PRJ_ROOT/.keys/slop-request.key"
        if [ -z "''${SLOP_BROKER-}" ] && [ -f "$key" ]; then
          export SLOP_BROKER=ssh:slop@palace.h.nul.ie
          export SLOP_SSH="ssh -i $key -o IdentitiesOnly=yes -o IdentityAgent=none"
        fi
        exec ${pkgs.slop}/bin/slop "$@"
      '';
    }
    {
      name = "slop-approve";
      category = "utilities";
      help = "Answer slop-broker requests; its key stays outside the checkout, where agents can't read it";
      command = ''exec ${pkgs.slop-approve}/bin/slop-approve "$@"'';
    }
    {
      name = "ragenix";
      category = "utilities";
      help = "age-encrypted secrets for NixOS";
      command = ''exec ${pkgs.ragenix}/bin/ragenix --identity "$PRJ_ROOT/.keys/dev.key" "$@"'';
    }
    {
      name = "qemu-genmac";
      category = "utilities";
      help = "Generate MAC address suitable for QEMU";
      command = ''printf "52:54:00:%02x:%02x:%02x\n" $((RANDOM%256)) $((RANDOM%256)) $((RANDOM%256))'';
    }
    {
      name = "ssh-get-ed25519";
      category = "utilities";
      help = "Print the ed25519 pubkey for a host";
      command = "${pkgs.openssh}/bin/ssh-keyscan -t ed25519 \"$1\" 2> /dev/null | awk '{ print $2 \" \" $3 }'";
    }
    {
      name = "ssh-machine";
      category = "utilities";
      help = "Connect to a box, home-manager config or NixOS container by name";
      command = ''exec ${sshMachine}/bin/ssh-machine "$@"'';
    }
    {
      name = "flush-recursor-cache";
      category = "utilities";
      help = "Flush the PowerDNS Recursor cache on one or more boxes by deploy node name";
      command = ''
        if [ "$#" -eq 0 ] || [ "$1" = --help ]; then
          echo "Usage: flush-recursor-cache <host> [<host> ...]"
          exit 0
        fi

        status=0
        for host in "$@"; do
          printf '%s\n' "Flushing the recursor cache on $host"
          if ! ${sshMachine}/bin/ssh-machine "$host" \
            "doas -n rec_control --config-dir=/run/pdns-recursor wipe-cache '.\$'" </dev/null; then
            printf 'Cache flush failed on %s\n' "$host" >&2
            status=1
          fi
        done

        exit "$status"
      '';
    }
    {
      name = "docs";
      category = "utilities";
      help = "Preview Markdown docs in the browser (default: `docs/README.md`)";
      command = ''
        if [ $# -eq 0 ] || [[ "$1" == -* ]]; then
          set -- "$PRJ_ROOT/docs/README.md" "$@"
        fi
        exec ${pkgs.go-grip}/bin/go-grip "$@"
      '';
    }
    {
      name = "json2nix";
      category = "utilities";
      help = "Convert JSON to formatted Nix";
      command = "nix eval --impure --expr 'builtins.fromJSON (builtins.readFile /dev/stdin)' | ${pkgs.nixfmt}/bin/nixfmt -";
    }

    {
      name = "fmt";
      category = "tasks";
      help = pkgs.nixpkgs-fmt.meta.description;
      command = ''exec "${pkgs.nixpkgs-fmt}/bin/nixpkgs-fmt" "$@"'';
    }
    {
      name = "home-switch";
      category = "tasks";
      help = "Run `home-manager switch`";
      command = ''home-manager switch --flake . "$@"'';
    }
    {
      name = "build-system";
      category = "tasks";
      help = "Build NixOS configuration";
      command = ''nix build "''${@:2}" ".#nixosConfigurations.\"$1\".config.system.build.toplevel"'';
    }
    {
      name = "openwrt-config";
      category = "tasks";
      help = "Diff, apply or confirm an OpenWrt box's declarative configuration";
      command = ''exec ${pkgs.python3.interpreter} ${./openwrt-config.py} "$@"'';
    }
    {
      name = "check-system";
      category = "utilities";
      help = "Evaluate NixOS configuration (check validity without building)";
      command = ''nix eval "''${@:2}" ".#nixosConfigurations.\"$1\".config.system.build.toplevel.drvPath"'';
    }
    {
      name = "bird-config";
      category = "utilities";
      help = "Print boxes' generated BIRD config, or diff it against a Git revision (`--diff <rev>`)";
      command = ''
        set -euo pipefail

        rev=
        if [ "''${1-}" = --diff ]; then
          rev="$2"
          shift 2
        fi
        if [ $# -eq 0 ]; then
          echo "usage: bird-config [--diff <rev>] <box>..." >&2
          exit 1
        fi

        render() {
          nix eval --raw "$1#nixosConfigurations.\"$2\".config.services.bird.config"
        }

        if [ -z "$rev" ]; then
          for box in "$@"; do render "$PRJ_ROOT" "$box"; done
          exit
        fi

        base="git+file://$PRJ_ROOT?rev=$(git -C "$PRJ_ROOT" rev-parse "$rev^{commit}")"
        status=0
        for box in "$@"; do
          old="$(render "$base" "$box")"
          new="$(render "$PRJ_ROOT" "$box")"
          diff -u --label "$box ($rev)" --label "$box" <(echo "$old") <(echo "$new") || status=1
        done
        exit $status
      '';
    }
    {
      name = "build-n-switch";
      category = "tasks";
      help = "Shortcut to nixos-rebuild for this flake";
      command = ''
        # HACK: Upstream changes in Git + Nix makes this necessary
        # https://github.com/NixOS/nix/issues/10202
        doas git config --global --add safe.directory "$PWD"
        # doas drops the devshell's NIX_USER_CONF_FILES, including accept-flake-config.
        doas nixos-rebuild --accept-flake-config --flake . "$@"
      '';
    }
    {
      name = "run-vm";
      category = "tasks";
      help = "Run NixOS configuration as a VM";
      command =
        ''
          cd "$PRJ_ROOT"
          tmp="$(mktemp -d nix-vm.XXXXXXXXXX --tmpdir)"
          install -Dm0400 "${devKey}" "$tmp/xchg/dev.key"
          TMPDIR="$tmp" USE_TMPDIR=1 nix run ".#nixosConfigurations.\"$1\".config.my.buildAs.devVM"
        '';
    }
    {
      name = "build-iso";
      category = "tasks";
      help = "Build NixOS configuration into an ISO";
      command = ''nix build "''${@:2}" ".#nixfiles.config.nixos.systems.\"$1\".configuration.config.my.buildAs.iso"'';
    }
    {
      name = "build-kexec";
      category = "tasks";
      help = "Build NixOS configuration as kexec tree";
      command = ''nix build "''${@:2}" ".#nixfiles.config.nixos.systems.\"$1\".configuration.config.my.buildAs.kexecTree"'';
    }
    {
      name = "build-netboot";
      category = "tasks";
      help = "Build NixOS configuration as netboot tree";
      command = ''nix build "''${@:2}" ".#nixfiles.config.nixos.systems.\"$1\".configuration.config.my.buildAs.netbootTree"'';
    }
    {
      name = "build-home";
      category = "tasks";
      help = "Build home-manager configuration";
      command = ''nix build "''${@:2}" ".#homeConfigurations.\"$1\".activationPackage"'';
    }
    {
      name = "update-nixpkgs";
      category = "tasks";
      help = "Update nixpkgs flake inputs";
      command = ''nix flake update nixpkgs-{unstable,stable,mine,mine-stable}'';
    }
    {
      name = "update-home-manager";
      category = "tasks";
      help = "Update home-manager flake inputs";
      command = ''nix flake update home-manager-{unstable,stable}'';
    }
    {
      name = "update-bgp-peers";
      category = "tasks";
      help = "Refresh `lib/peeringdb.toml` from PeeringDB for the BGP routers";
      command = ''nix run .#update-bgp-peers -- "$@"'';
    }
    {
      name = "ripe-aut-num";
      category = "tasks";
      help = "Generate our RIPE `aut-num` routing policy from the BGP sessions (`--diff` against the live one)";
      command = ''nix run .#ripe-aut-num -- "$@"'';
    }
    {
      name = "update-installer";
      category = "tasks";
      help = "Update installer tag (to trigger new release)";
      command = ''git tag -f installer && git push -f origin installer'';
    }
  ];
}
