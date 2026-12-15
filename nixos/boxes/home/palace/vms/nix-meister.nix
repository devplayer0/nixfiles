{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c.home) domain prefixes vips;
in
{
  nixos.systems.nix-meister = {
    system = "x86_64-linux";
    nixpkgs = "mine-stable";
    home-manager = "mine-stable";

    # The routers limit traffic from the untrusted VLAN to the Internet
    assignments = lib.my.withPub { name = "nix-meister"; on = "untrusted"; index = 8; block = lib.my.c.as211024.blocks.v4.home; } {
      inherit domain;
      mtu = prefixes.untrusted.mtu;
      ipv4 = {
        address = net.cidr.host 6 prefixes.untrusted.v4;
        mask = 24;
        gateway = vips.untrusted.v4;
      };
      ipv6 = {
        iid = "::6";
        address = net.cidr.host 6 prefixes.untrusted.v6;
      };
    };

    configuration = { lib, modulesPath, config, assignments, ... }:
    let
      inherit (lib) mkMerge;
      inherit (lib.my) networkdAssignment;
    in
    {
      imports = [
        "${modulesPath}/profiles/qemu-guest.nix"
      ];

      config = {
        boot = {
          # Load the passed-through ConnectX VF even when PCI probing doesn't autoload it.
          kernelModules = [ "kvm-amd" "mlx5_core" ];
          kernelParams = [ "console=ttyS0,115200n8" ];
          initrd = {
            availableKernelModules = [ "virtio_pci" "ahci" "sr_mod" "virtio_blk" ];
            kernelModules = [ "dm-snapshot" ];
          };
        };

        hardware = {
          enableRedistributableFirmware = true;
        };

        fileSystems = {
          "/boot" = {
            device = "/dev/disk/by-partlabel/esp";
            fsType = "vfat";
          };
          "/nix" = {
            device = "/dev/main/nix-meister-nix";
            fsType = "ext4";
          };
          "/persist" = {
            device = "/dev/main/nix-meister-persist";
            fsType = "ext4";
            neededForBoot = true;
          };
        };

        networking = { inherit domain; };

        nix.settings = {
          min-free = 20 * 1024 * 1024 * 1024;
          max-free = 50 * 1024 * 1024 * 1024;
        };

        services = {
          fstrim.enable = true;

          # Builds commits for `slop-broker` on `palace`, reached over SSH with a forced command
          slop-broker-builder = {
            enable = true;
            repository = "git@git.nul.ie:dev/nixfiles.git";
            keyFile = config.age.secrets."nix-meister/slop-broker-git.key".path;
            brokerKeys = [ (lib.trim (builtins.readFile lib.my.c.sshKeyFiles.deploy)) ];
          };
        };

        my = {
          server.enable = true;

          # Runs agent-written Nix on `untrusted`, so it gets no shared secrets (`user-passwd.txt`)
          user = {
            passwordSecret = null;
            config = {
              password = null;
              hashedPassword = "!";
            };
          };

          secrets = {
            key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIF2XPYL1AkOkcy6mDHtzi8FRu6dkbHPc0Cbcwlrv+FiX";
            files = {
              # Read-only deploy key for `dev/nixfiles` on Gitea
              "nix-meister/slop-broker-git.key" = {
                owner = "slop-broker-build";
                group = "slop-broker-build";
                mode = "0400";
              };
            };
          };
        };

        systemd.network = {
          links = {
            "10-lan-untrusted" = {
              matchConfig = {
                Driver = "mlx5_core";
                PermanentMACAddress = "52:54:00:66:c3:6e";
              };
              linkConfig = {
                Name = "lan-untrusted";
                MTUBytes = toString prefixes.untrusted.mtu;
              };
            };
          };
          networks = {
            "80-lan-untrusted" = mkMerge [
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
        };
      };
    };
  };
}
