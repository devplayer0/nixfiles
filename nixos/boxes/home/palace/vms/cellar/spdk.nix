{ lib, pkgs, config, assignments, allAssignments, ... }:
let
  inherit (lib) mapAttrsToList optionalAttrs;
  inherit (lib.my.nft) matchSaddr;
in
{
  config = {
    boot.blacklistedKernelModules = [ "nvme" ];

    systemd.services = {
      spdk-tgt.after = [ "systemd-networkd-wait-online@lan-hi.service" ];
    };

    my = {
      # NVMe/TCP for hosts with `tcpFallback` (RDMA doesn't pass through netfilter)
      firewall.extraRules = ''
        table inet filter {
          chain input {
            ${matchSaddr allAssignments.castle.hi "tcp dport 4420 accept"}
          }
        }
      '';

      spdk = {
        enable = true;
        extraArgs = "--mem-channels 2 --cpumask 0xffff";
        # `spdk-debug` exposes the RAID as /dev/ublkb1 (e.g. to edit its partition table)
        debug.ublkDisks = [ "NVMeRaid" ];
        config.subsystems =
        let
          nvmeAttaches = mapAttrsToList (name: bdf: {
            method = "bdev_nvme_attach_controller";
            params = {
              hostnqn =
                "nqn.2014-08.org.nvmexpress:uuid:2b16606f-b82c-49f8-9b20-a589dac8b775";
              trtype = "PCIe";
              inherit name;
              traddr = bdf;
            };
          }) {
            "NVMe0" = "02:00.0";
            "NVMe1" = "03:00.0";
            "NVMe2" = "04:00.0";
          };

          nvmfListener' = trtype: extraParams: nqn: {
            method = "nvmf_subsystem_add_listener";
            params = {
              inherit nqn;
              listen_address = {
                adrfam = "IPv4";
                traddr = assignments.hi.ipv4.address;
                trsvcid = "4420";
                inherit trtype;
              };
              secure_channel = false;
            } // extraParams;
          };
          nvmfListener = nvmfListener' "RDMA" { };
          # `tcpFallback` adds a TCP listener that ANA marks non-optimised, so a host with multipath
          # prefers RDMA but keeps its disk over TCP when its RDMA device goes away (e.g. on suspend)
          nvmfBdev = { nqn, hostnqn, extraHostnqns ? [ ], bdev, serial, tcpFallback ? false }: [
            {
              method = "nvmf_create_subsystem";
              params = {
                inherit nqn;
                serial_number = serial;
              } // optionalAttrs tcpFallback { ana_reporting = true; };
            }
          ] ++ (if tcpFallback then [
            (nvmfListener' "RDMA" { ana_state = "optimized"; } nqn)
            (nvmfListener' "TCP" { ana_state = "non_optimized"; } nqn)
          ] else [
            (nvmfListener nqn)
          ]) ++ map (host: {
            method = "nvmf_subsystem_add_host";
            params = { inherit nqn host; };
          }) ([ hostnqn ] ++ extraHostnqns) ++ [
            {
              method = "nvmf_subsystem_add_ns";
              params = {
                inherit nqn;
                namespace = {
                  bdev_name = bdev;
                  nsid = 1;
                };
              };
            }
          ];
        in
        {
          # Sized with `scripts/calc-iobuf.py` for the 16-core mask: the bdev and accel caches
          # plus the RDMA and TCP transports', with headroom for in-flight I/O
          iobuf = [
            {
              method = "iobuf_set_options";
              params = {
                small_pool_count = 16384;
                large_pool_count = 2048;
              };
            }
          ];

          scheduler = [
            {
              method = "framework_set_scheduler";
              params.name = "dynamic";
            }
          ];

          bdev = [
            {
              method = "bdev_set_options";
              params.bdev_auto_examine = false;
            }
          ] ++ nvmeAttaches ++ [
            {
              method = "bdev_raid_create";
              params = {
                base_bdevs = [ "NVMe0n1" "NVMe1n1" "NVMe2n1" ];
                name = "NVMeRaid";
                raid_level = "raid0";
                strip_size_kb = 64;
              };
            }
            {
              method = "bdev_examine";
              params.name = "NVMeRaid";
            }
            { method = "bdev_wait_for_examine"; }
          ];

          nvmf = [
            {
              method = "nvmf_create_transport";
              params = {
                trtype = "RDMA";
                # The default takes whatever the shared pool has left, starving the other caches
                iobuf_small_cache_size = 32;
                iobuf_large_cache_size = 32;
              };
            }
            {
              method = "nvmf_create_transport";
              params = {
                trtype = "TCP";
                # Only a fallback path, so it gets by with smaller caches
                iobuf_small_cache_size = 16;
                iobuf_large_cache_size = 16;
              };
            }
            (nvmfListener "nqn.2014-08.org.nvmexpress.discovery")
          ] ++ (nvmfBdev {
            bdev = "NVMeRaidp1";
            nqn = "nqn.2016-06.io.spdk:river";
            hostnqn =
              "nqn.2014-08.org.nvmexpress:uuid:12b52d80-ccb6-418d-9b2e-2be34bff3cd9";
            serial = "SPDK00000000000001";
          }) ++ (nvmfBdev {
            bdev = "NVMeRaidp2";
            nqn = "nqn.2016-06.io.spdk:castle";
            hostnqn =
              "nqn.2014-08.org.nvmexpress:uuid:2230b066-a674-4f45-a1dc-f7727b3a9e7b";
            serial = "SPDK00000000000002";
            # Its ConnectX's RDMA device is torn down on suspend
            tcpFallback = true;
          }) ++ (nvmfBdev {
            bdev = "NVMeRaidp3";
            nqn = "nqn.2016-06.io.spdk:sfh";
            hostnqn =
              "nqn.2014-08.org.nvmexpress:uuid:85d7df36-0de0-431b-b06e-51f7c0a455b4";
            serial = "SPDK00000000000003";
          }) ++ (nvmfBdev {
            # `slop-cannon`'s disk; `palace` connects it and hands it to the VM. `castle` may too,
            # so the VM can migrate there
            bdev = "NVMeRaidp4";
            nqn = "nqn.2016-06.io.spdk:slop-cannon";
            hostnqn =
              "nqn.2014-08.org.nvmexpress:uuid:a5b573fe-59e0-4760-802d-4b6d2df6dcf2";
            extraHostnqns = [
              "nqn.2014-08.org.nvmexpress:uuid:2230b066-a674-4f45-a1dc-f7727b3a9e7b"
            ];
            serial = "SPDK00000000000004";
          }) ++ (nvmfBdev {
            # `nix-meister`'s disk; `palace` connects it and hands it to the VM
            bdev = "NVMeRaidp5";
            nqn = "nqn.2016-06.io.spdk:nix-meister";
            hostnqn =
              "nqn.2014-08.org.nvmexpress:uuid:a5b573fe-59e0-4760-802d-4b6d2df6dcf2";
            serial = "SPDK00000000000005";
          });
        };
      };
    };
  };
}
