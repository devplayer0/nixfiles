{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c.home) domain prefixes vips;

  # The guest reads the runner's registration token from this QEMU firmware config entry.
  tokenFwCfg = "opt/castle-ci/runner-token";
  # Disk serial of the squashfs image holding the guest system's closure
  storeSerial = "store";
in
{
  nixos.systems = {
    # Gitea Actions runner VM on `castle`, built and started with `castle`'s config. It keeps
    # its own Nix store across jobs and copies in its system from an image when it boots.
    castle-ci = {
      system = "x86_64-linux";
      nixpkgs = "mine";

      assignments.untrusted = {
        name = "castle-ci";
        inherit domain;
        mtu = prefixes.untrusted.mtu;
        ipv4 = {
          address = net.cidr.host 7 prefixes.untrusted.v4;
          mask = 24;
          gateway = vips.untrusted.v4;
        };
        ipv6 = {
          iid = "::7";
          address = net.cidr.host 7 prefixes.untrusted.v6;
        };
      };

      configuration = { lib, pkgs, modulesPath, config, assignments, ... }:
        let
          inherit (lib) mkForce mkMerge;
          inherit (lib.my) networkdAssignment;

          runnerUser = "gitea-runner";
          tokenFile = "/run/castle-ci/runner.env";

          storeDevice = "dev-disk-by\\x2did-virtio\\x2d${storeSerial}.device";
          seedStore = pkgs.writeShellScript "castle-ci-seed-store" ''
            set -euo pipefail
            export PATH=/bin:${lib.makeBinPath [ pkgs.coreutils ]}

            mkdir -p /run/seed
            mount -t squashfs -o ro /dev/disk/by-id/virtio-${storeSerial} /run/seed

            # Also the source of the `/persist` bind mount
            mkdir -p /sysroot/nix/persist

            store=/sysroot/nix/store
            mkdir -p "$store"
            chown 0:${toString config.ids.gids.nixbld} "$store"
            chmod 1775 "$store"
            rm -rf "$store"/.seed-*

            # Copy each missing path under a temporary name, so an interrupted copy is never
            # mistaken for a complete one.
            copied=0
            for path in /run/seed/*; do
              name="$(basename "$path")"
              [ "$name" = nix-path-registration ] && continue
              if [ -e "$store/$name" ] || [ -L "$store/$name" ]; then
                continue
              fi

              cp -a "$path" "$store/.seed-$name"
              mv "$store/.seed-$name" "$store/$name"
              copied=$((copied + 1))
            done

            # Registered once the system is up
            cp /run/seed/nix-path-registration /sysroot/nix/.seed-registration

            umount /run/seed
            echo "Seeded $copied store paths from the image"
          '';
        in
        {
          imports = [ "${modulesPath}/profiles/qemu-guest.nix" ];

          config = {
            boot = {
              loader.grub.enable = false;
              kernelParams = [ "console=ttyS0,115200n8" ];
              kernelModules = [ "kvm-amd" "qemu_fw_cfg" ];
              initrd = {
                availableKernelModules = [ "virtio_pci" "virtio_blk" ];
                kernelModules = [ "squashfs" ];
                systemd = {
                  storePaths = [ seedStore ];
                  services.castle-ci-seed-store = {
                    description = "Seed the Nix store from the system image";
                    requires = [ storeDevice ];
                    after = [ storeDevice ];
                    unitConfig = {
                      RequiresMountsFor = "/sysroot/nix";
                      DefaultDependencies = false;
                    };
                    before = [
                      "sysroot-persist.mount"
                      "initrd-find-nixos-closure.service"
                      "initrd-nixos-activation.service"
                      "initrd.target"
                    ];
                    requiredBy = [ "initrd.target" ];
                    serviceConfig = {
                      Type = "oneshot";
                      RemainAfterExit = true;
                      ExecStart = seedStore;
                      StandardOutput = "journal+console";
                      StandardError = "journal+console";
                    };
                  };
                };
              };

              # Register the seeded paths, so the guest's Nix treats them as valid
              postBootCommands = ''
                if [ -e /nix/.seed-registration ]; then
                  ${config.nix.package}/bin/nix-store --load-db < /nix/.seed-registration
                  rm /nix/.seed-registration
                fi
              '';
            };

            fileSystems = {
              "/nix" = {
                device = "/dev/disk/by-id/virtio-nix";
                fsType = "ext4";
                autoFormat = true;
                neededForBoot = true;
              };
              "/persist" = {
                device = "/nix/persist";
                fsType = "none";
                options = [ "bind" ];
                depends = [ "/nix" ];
                neededForBoot = true;
              };
            };

            networking = { inherit domain; };

            nix = {
              settings = {
                sandbox-fallback = false;
                max-jobs = "auto";
                cores = 6;
                system-features = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
                allowed-users = [ "root" runnerUser ];
                min-free = 20 * 1024 * 1024 * 1024;
                max-free = 50 * 1024 * 1024 * 1024;
              };
              registry = mkForce { };
              gc.dates = "weekly";
            };

            users = with lib.my.c.ids; {
              users = {
                ${runnerUser} = {
                  isSystemUser = true;
                  uid = uids.gitea-runner;
                  group = runnerUser;
                  home = "/var/lib/gitea-runner";
                  # Lets host-mode jobs use `/dev/kvm`
                  extraGroups = [ "kvm" ];
                };
                root.openssh.authorizedKeys.keyFiles = [ lib.my.c.sshKeyFiles.me ];
              };
              groups.${runnerUser}.gid = gids.gitea-runner;
            };

            services = {
              openssh.settings.PermitRootLogin = "prohibit-password";
              bootvine.enable = mkForce false;

              gitea-actions-runner.instances.main = {
                enable = true;
                name = "castle-ci";
                labels = [
                  # Jobs that run in the VM itself, using its Nix daemon and persistent store
                  "nix-kvm:host"
                  "debian-node-trixie:docker://node:24-trixie"
                  "ubuntu-26.04:docker://git.nul.ie/dev/actions-ubuntu:26.04"
                ];
                url = "https://git.${lib.my.c.pubDomain}";
                inherit tokenFile;
                hostPackages = with pkgs; [
                  bash coreutils findutils gnugrep gnused gawk gnutar gzip xz
                  curl wget git jq nodejs openssh python3
                  config.nix.package
                ];
                settings = {
                  runner = {
                    capacity = 4;
                    timeout = "8h";
                  };
                  container = {
                    network = "podman";
                    privileged = true;
                  };
                };
              };
            };

            virtualisation.podman.enable = true;

            systemd = {
              network = {
                links."10-lan-untrusted" = {
                  matchConfig.MACAddress = "52:54:00:ec:17:be";
                  linkConfig.Name = "lan-untrusted";
                };
                networks."80-lan-untrusted" = mkMerge [
                  (networkdAssignment "lan-untrusted" assignments.untrusted)
                  {
                    # As `untrusted`'s DHCP and RAs hand out; the routers' resolvers aren't reachable
                    networkConfig.DNS = [
                      "1.1.1.1" "1.0.0.1"
                      "2606:4700:4700::1111" "2606:4700:4700::1001"
                    ];
                  }
                ];
              };

              services = {
                castle-ci-runner-token = {
                  description = "Read the runner token from the host";
                  before = [ "gitea-runner-main.service" ];
                  requiredBy = [ "gitea-runner-main.service" ];
                  serviceConfig = {
                    Type = "oneshot";
                    RemainAfterExit = true;
                    RuntimeDirectory = "castle-ci";
                    RuntimeDirectoryPreserve = true;
                  };
                  script = ''
                    install -m 0400 -o ${runnerUser} -g ${runnerUser} \
                      /sys/firmware/qemu_fw_cfg/by_name/${tokenFwCfg}/raw ${tokenFile}
                  '';
                };

                gitea-runner-main.serviceConfig = {
                  DynamicUser = mkForce false;
                  User = runnerUser;
                  Group = runnerUser;
                };

                # Hand memory back to `castle` (through free page reporting) when it's idle
                drop-caches = {
                  description = "Drop clean page caches";
                  serviceConfig.Type = "oneshot";
                  script = "echo 1 > /proc/sys/vm/drop_caches";
                  startAt = "*:0/10";
                };
              };

              services.nixfiles-mutable.enable = false;
            };

            documentation.enable = false;

            my = {
              deploy.enable = false;
              user.enable = false;
              gui.enable = false;

              tmproot = {
                size = "4G";
                persistence.config.directories = [ "/var/lib/containers" ];
              };
            };
          };
        };
    };

    castle.configuration = { lib, pkgs, config, systems, ... }:
      let
        inherit (lib) concatStringsSep mkMerge;
        inherit (lib.my) vm mkVLAN;
        inherit (lib.my.c) networkd;
        inherit (lib.my.c.home) vlans;

        guest = systems.castle-ci.configuration.config;
        toplevel = guest.system.build.toplevel;
        cmdline = concatStringsSep " " ([ "init=${toplevel}/init" ] ++ guest.boot.kernelParams);
        # The guest's closure, which the guest copies into its own store
        storeImage = pkgs.callPackage "${pkgs.path}/nixos/lib/make-squashfs.nix" {
          fileName = "castle-ci-store";
          storeContents = [ toplevel ];
          # Uncompressed, since decompressing it made copying CPU-bound
          comp = null;
        };
      in
      {
        systemd = {
          network = {
            netdevs = mkVLAN "lan-ut-phy" vlans.untrusted // {
              "25-lan-untrusted".netdevConfig = {
                Name = "lan-untrusted";
                Kind = "bridge";
                MTUBytes = toString prefixes.untrusted.mtu;
              };
            };
            networks = {
              "30-et100g".vlan = [ "lan-ut-phy" ];
              # The box itself has no address on `untrusted`; only the VM does.
              "45-lan-ut-phy" = {
                matchConfig.Name = "lan-ut-phy";
                linkConfig.MTUBytes = toString prefixes.untrusted.mtu;
                networkConfig = networkd.noL3 // {
                  Bridge = "lan-untrusted";
                };
              };
              "45-lan-untrusted" = {
                matchConfig.Name = "lan-untrusted";
                linkConfig.RequiredForOnline = "carrier";
                networkConfig = networkd.noL3;
              };
            };
          };

          services."vm@castle-ci" = {
            # CI yields to the desktop
            serviceConfig = {
              CPUWeight = 20;
              IOWeight = 20;
            };
          };
        };

        my = {
          secrets.files."gitea/actions-runner.env" = { };

          vms.instances.castle-ci = {
            uuid = "305a8a2d-6b82-4075-a686-6797d2b1dff5";
            cpu = "host,topoext";
            # Overcommitted so builds can burst; `vm@castle-ci` has a low CPU weight
            smp = {
              cpus = 16;
              threads = 2;
            };
            memory = 32768;
            enableUEFI = false;
            vga = "none";
            spice.enable = false;
            cleanShutdown.timeout = 120;
            networks.untrusted = {
              bridge = "lan-untrusted";
              ifname = "vm-castle-ci";
              mac = "52:54:00:ec:17:be";
              waitOnline = "carrier";
            };
            drives = [
              (mkMerge [ (vm.lvmDisk'' "nix" "nvmeof" "castle-ci") { frontendOpts.serial = "nix"; } ])
              {
                name = "store";
                backend = {
                  driver = "file";
                  filename = "${storeImage}";
                  read-only = "on";
                };
                format = {
                  driver = "raw";
                  read-only = "on";
                };
                frontendOpts.serial = storeSerial;
              }
            ];
            qemuFlags = [
              "kernel ${toplevel}/kernel"
              "initrd ${toplevel}/initrd"
              "append '${cmdline}'"
              "fw_cfg name=${tokenFwCfg},file=${config.age.secrets."gitea/actions-runner.env".path}"
              # Free page reporting returns memory the guest frees to the host
              "device virtio-balloon-pci,free-page-reporting=on,deflate-on-oom=on"
            ];
          };
        };
      };
  };
}
