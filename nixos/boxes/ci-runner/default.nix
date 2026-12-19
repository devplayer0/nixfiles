{ ... }:
{
  nixos.systems.ci-runner = {
    system = "x86_64-linux";
    nixpkgs = "mine";

    configuration = { lib, pkgs, modulesPath, config, ... }:
    let
      inherit (lib) mkForce;

      runnerUser = "gitea-runner";
      runnerHome = "/var/lib/gitea-runner";
      networkUnit = "80-ether.network";
      runner = lib.getExe config.services.gitea-actions-runner.package;

      runnerConfig = (pkgs.formats.yaml { }).generate "gitea-runner.yaml" {
        runner = {
          file = "${runnerHome}/.runner";
          capacity = 1;
          timeout = "8h";
        };
        cache.enabled = false;
        host.workdir_parent = "${runnerHome}/work";
      };

      bootstrap = pkgs.writers.writePython3 "ci-runner-bootstrap" { } ./bootstrap.py;
    in
    {
      imports = [
        "${modulesPath}/profiles/qemu-guest.nix"
      ];

      config = {
        boot = {
          kernelParams = [ "console=tty1" "console=ttyS0,115200n8" ];
          growPartition = true;

          # Boots with BIOS or UEFI, whichever the provider's image settings choose
          loader = {
            timeout = 0;
            systemd-boot.enable = false;
            grub = {
              enable = true;
              # Only used while building the image
              device = "/dev/vda";
              efiSupport = true;
              efiInstallAsRemovable = true;
              memtest86.enable = false;
            };
          };
        };

        fileSystems = {
          "/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
            autoResize = true;
          };
          "/boot" = {
            device = "/dev/disk/by-label/ESP";
            fsType = "vfat";
          };
        };

        networking.hostName = "ci-runner";

        systemd.network.networks."${lib.removeSuffix ".network" networkUnit}" = {
          matchConfig.Type = "ether";
          networkConfig = {
            DHCP = "ipv4";
            IPv6AcceptRA = true;
          };
          linkConfig.RequiredForOnline = "routable";
        };

        # Jobs run as an untrusted Nix user, so everything the daemon needs is set here
        nix = {
          settings = {
            sandbox-fallback = false;
            max-jobs = "auto";
          };
          gc.automatic = false;

          # The `pkgs` entry would put a nixpkgs source in the image
          registry = mkForce { };
        };

        users = with lib.my.c.ids; {
          users.${runnerUser} = {
            isSystemUser = true;
            uid = uids.gitea-runner;
            group = runnerUser;
            home = runnerHome;
          };
          groups.${runnerUser}.gid = gids.gitea-runner;

          # No passwords or secrets; SSH keys only, for debugging
          users.root.openssh.authorizedKeys.keyFiles = [ lib.my.c.sshKeyFiles.me ];
        };

        services = {
          openssh.settings.PermitRootLogin = "prohibit-password";
          # Hides unit status on the console, which is all the provider's console log shows
          bootvine.enable = mkForce false;
        };

        systemd = {
          tmpfiles.rules = [
            "d ${runnerHome} 0750 ${runnerUser} ${runnerUser} -"
          ];

          services = {
            # Puts the whole flake source in the closure, so the image would change on every commit
            nixfiles-mutable.enable = false;

            ci-runner-bootstrap = {
              description = "Register an ephemeral CI runner from instance metadata";
              wants = [ "network-online.target" ];
              after = [ "network-online.target" "systemd-tmpfiles-setup.service" ];
              path = with pkgs; [ util-linux systemd ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                # The provider's console log shows how a runner came up
                StandardOutput = "journal+console";
                StandardError = "journal+console";
                ExecStart = lib.escapeShellArgs [
                  bootstrap
                  "--runner" runner
                  "--config" runnerConfig
                  "--state" runnerHome
                  "--user" runnerUser
                  "--network-unit" networkUnit
                ];
              };
              unitConfig.FailureAction = "poweroff";
            };

            gitea-runner = {
              description = "Ephemeral Gitea Actions runner";
              requires = [ "ci-runner-bootstrap.service" ];
              after = [ "ci-runner-bootstrap.service" ];
              wantedBy = [ "multi-user.target" ];

              # Jobs run directly on the box (`:host` labels) with these tools
              path = with pkgs; [
                bash
                coreutils
                findutils
                gnugrep
                gnused
                gawk
                gnutar
                gzip
                xz
                curl
                git
                jq
                nodejs
                openssh
                python3
                config.nix.package
              ];
              environment.HOME = runnerHome;

              serviceConfig = {
                User = runnerUser;
                Group = runnerUser;
                StandardOutput = "journal+console";
                StandardError = "journal+console";
                WorkingDirectory = runnerHome;
                ExecStart = "${runner} daemon --once --config ${runnerConfig}";
              };

              # The box serves one job; the scaler deletes it once it's off
              unitConfig = {
                SuccessAction = "poweroff";
                FailureAction = "poweroff";
              };
            };
          };
        };

        documentation.enable = false;

        my = {
          deploy.enable = false;
          tmproot.enable = false;

          # The primary user's home-manager environment and the GUI defaults would make up most of
          # the image
          user.enable = false;
          gui.enable = false;

          # Keeps jobs from reading the registration token in user-data
          firewall.extraRules = ''
            table inet filter {
              chain output {
                ip daddr 169.254.169.254 meta skuid != 0 reject
                ip6 daddr fe80::a9fe:a9fe meta skuid != 0 reject
              }
            }
          '';

          buildAs.openstack = import "${modulesPath}/../lib/make-disk-image.nix" {
            inherit lib config pkgs;
            name = "ci-runner-image";
            baseName = "ci-runner";
            format = "qcow2-compressed";
            partitionTableType = "hybrid";
            copyChannel = false;
          };
        };
      };
    };
  };
}
