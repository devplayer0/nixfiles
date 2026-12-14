{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) networkd;
  inherit (lib.my.c.home) domain vlans prefixes vips vlanDns roceBootModules;

  hiV6 = net.cidr.host (65536*3+1) prefixes.hi.v6;
in
{
  nixos.systems.castle = {
    system = "x86_64-linux";
    nixpkgs = "mine";
    home-manager = "mine";

    assignments = {
      hi = {
        name = "hi.castle";
        inherit domain;
        ipv4 = {
          address = net.cidr.host 40 prefixes.hi.v4;
          mask = 22;
          gateway = vips.hi.v4;
        };
        ipv6 = {
          iid = "::3:1";
          address = hiV6;
          # The PTR names the box itself (`pub`)
          genPTR = false;
        };
      };
      # Public address, routed to `hi` by the home routers
      pub = {
        inherit domain;
        ipv4 = {
          address = net.cidr.host 1 lib.my.c.as211024.blocks.v4.home;
          mask = 32;
          gateway = null;
        };
        # `hi`'s IPv6 address is public already, so the box's name gets it too
        ipv6.address = hiV6;
      };
    };

    configuration = { lib, pkgs, modulesPath, config, systems, assignments, allAssignments, ... }:
      let
        inherit (lib) mkIf mkMerge mkForce;
        inherit (lib.my) mkVLAN networkdAssignment;
      in
      {
        hardware = {
          enableRedistributableFirmware = true;
          cpu = {
            amd.updateMicrocode = true;
          };
          graphics.extraPackages = with pkgs; [
            intel-media-driver
          ];
          bluetooth.enable = true;
        };

        boot = {
          loader = {
            efi.canTouchEfiVariables = false;
            timeout = 10;
          };
          kernelPackages = lib.my.c.kernel.latest pkgs;
          extraModulePackages = [
            (config.boot.kernelPackages.callPackage ./igc-wol.nix { })
          ];
          extraModprobeConfig = ''
            options igc wol_allow_100mbps=1
          '';
          kernelModules = [ "kvm-amd" "dm-snapshot" ];
          kernelParams = [ "amd_iommu=on" "amd_pstate=passive" ];
          kernelPatches = [
            # {
            #   # https://gitlab.freedesktop.org/drm/amd/-/issues/2354
            #   name = "drm-amd-display-fix-flickering-caused-by-S-G-mode";
            #   patch = ./0001-drm-amd-display-fix-flickering-caused-by-S-G-mode.patch;
            # }
          ];
          initrd = {
            availableKernelModules = [
              "thunderbolt" "xhci_pci" "nvme" "ahci" "usbhid" "usb_storage" "sd_mod"
              "8021q"
            ] ++ roceBootModules;
            systemd.network = {
              netdevs = mkVLAN "lan-hi" vlans.hi;
              networks = {
                "10-et100g" = {
                  matchConfig.Name = "et100g";
                  vlan = [ "lan-hi" ];
                  linkConfig.RequiredForOnline = "no";
                  networkConfig = networkd.noL3;
                };
                "20-lan-hi" = networkdAssignment "lan-hi" assignments.hi;
              };
            };
          };

          binfmt.emulatedSystems = [ "aarch64-linux" "armv7l-linux" ];
        };

        fileSystems = {
          "/nix" = {
            device = "/dev/nvmeof/nix";
            fsType = "ext4";
          };
          "/persist" = {
            device = "/dev/nvmeof/persist";
            fsType = "ext4";
            neededForBoot = true;
          };

          "/home" = {
            device = "/dev/nvmeof/home";
            fsType = "ext4";
          };
        };

        security = { };

        services = {
          hardware = {
            bolt.enable = true;
          };

          lvm = {
            boot.thin.enable = true;
            dmeventd.enable = true;
          };
          fstrim.enable = true;

          resolved.settings.Resolve.LLMNR = mkForce true;

          pipewire.extraConfig.pipewire = {
            "10-buffer"."context.properties" = {
              "default.clock.quantum" = 128;
              "default.clock.max-quantum" = 128;
            };
          };
          blueman.enable = true;
          avahi.enable = true;
        };

        programs = {
          virt-manager.enable = true;
          wireshark = {
            enable = true;
            package = pkgs.wireshark;
          };
        };
        virtualisation.libvirtd.enable = true;

        networking = {
          inherit domain;
          firewall.enable = false;
        };

        environment.systemPackages = with pkgs; [
          dhcpcd
          pciutils
          usbutils
          lm_sensors
          linuxPackages.cpupower
          cifs-utils
          rpiboot
          rdma-core
          mstflint
          qperf
          ethtool
          android-tools
        ];

        nix = {
          gc.automatic = false;
          settings = {
            experimental-features = [ "recursive-nix" ];
            system-features = [ "nixos-test" "benchmark" "big-parallel" "kvm" "recursive-nix" ];
          };
        };

        systemd = {
          network = {
            netdevs = mkMerge [
              (mkVLAN "lan-hi" vlans.hi)
              (mkVLAN "lan-lo" vlans.lo)
              {
                "25-pub".netdevConfig = {
                  Name = "pub";
                  Kind = "dummy";
                };
              }
            ];
            links = {
              "10-et2.5g" = {
                matchConfig.MACAddress = "c8:7f:54:6e:17:0f";
                linkConfig.Name = "et2.5g";
              };
              "11-et10g" = {
                matchConfig.MACAddress = "c8:7f:54:6e:15:af";
                linkConfig.Name = "et10g";
              };
              "12-et100g" = {
                matchConfig.PermanentMACAddress = "24:8a:07:a8:fe:3a";
                linkConfig = {
                  Name = "et100g";
                  MTUBytes = toString lib.my.c.home.hiMTU;
                };
              };
            };
            networks = {
              "30-et100g" = {
                matchConfig.Name = "et100g";
                vlan = [ "lan-hi" "lan-lo" ];
                networkConfig.IPv6AcceptRA = false;
              };
              "40-lan-hi" = mkMerge [
                (networkdAssignment "lan-hi" assignments.hi)
                {
                  networkConfig = vlanDns "hi" // {
                    # So we don't drop the IP we use to connect to NVMe-oF!
                    KeepConfiguration = "static";
                  };
                }
              ];
              "45-lan-lo" = {
                matchConfig.Name = "lan-lo";
                # The parent carries hi's jumbo frames, but lo runs at the standard MTU;
                # without this the VLAN would inherit the parent's larger one.
                linkConfig.MTUBytes = "1500";
                networkConfig = {
                  DHCP = "ipv4";
                  IPv6AcceptRA = true;
                  UseDomains = false;
                };
                dhcpV4Config = {
                  UseDNS = false;
                  UseGateway = false;
                };
                ipv6AcceptRAConfig = {
                  UseDNS = false;
                  UseGateway = false;
                };
              };
              "50-pub" = {
                matchConfig.Name = "pub";
                address = [ "${assignments.pub.ipv4.address}/32" ];
                linkConfig.RequiredForOnline = "no";
              };
            };
          };
        };

        my = {
          tmproot.size = "24G";
          network.bbr = true;

          user = {
            config.extraGroups = [ "input" ];

            tmphome = false;
            homeConfig = {
              services = { };

              home = {
                packages = with pkgs; [
                  jacktrip
                  qpwgraph
                  boardie
                ];
              };

              programs = {
                claude-code = {
                  enable = true;
                };

                # Try `slop-broker` from here; both keys are generated locally
                slop = {
                  host = "palace.${domain}";
                  request = {
                    enable = true;
                    keyFile = "~/.ssh/slop-castle-request";
                  };
                  approve = {
                    enable = true;
                    keyFile = "~/.ssh/slop-castle-approve";
                  };
                };
              };

              services = {
                blueman-applet.enable = true;
                easyeffects.enable = true;
              };

              wayland.windowManager.sway = {
                config = {
                  output = {
                    HDMI-A-1 = {
                      transform = "270";
                      position = "0 0";
                      bg = "${./his-team-player.jpg} fill";
                    };
                    DP-1 = {
                      mode = "2560x1440@170Hz";
                      subpixel = "bgr";
                      position = "1440 560";
                    };
                    DP-2.position = "4000 560";
                  };
                };
              };

              my = {
                agents.antigravity.enable = true;
                gui = {
                  standalone = true;
                  manageGraphical = true;
                };
              };
            };
          };

          #deploy.generate.system.mode = "boot";
          secrets = {
            key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMlVuTzKObeaUuPocCF41IO/8X+443lzUJLuCIclt2vr";
          };
          netboot.client = {
            enable = true;
          };
          nvme = {
            uuid = "2230b066-a674-4f45-a1dc-f7727b3a9e7b";
            boot = {
              nqn = "nqn.2016-06.io.spdk:castle";
              address = "192.168.68.80";
            };
          };

          firewall = {
            enable = false;
          };

          monitoring = {
            enable = true;
            labels.role = "workstation";
          };
          gui.enable = true;
        };
      };
  };
}
