# Live migration of VMs between two hosts, and the FDB entries a guest needs while it runs on a
# host. See `docs/deployment.md#vm-live-migration`.
{ lib, pkgs, config, allAssignments, ... }:
let
  inherit (builtins) all attrValues elem filter head length;
  inherit (lib)
    concatStringsSep filterAttrs mapAttrsToList mkAfter mkIf mkMerge mkOption optional
    optionalString unique;
  inherit (lib.my) mkOpt' mkBoolOpt';

  cfg = config.my.vms;
  vmctl = import ./vmctl.nix { inherit pkgs; };
  here = config.system.name;

  # This host's side of a VM's migration, from the two systems it moves between
  migrationSide = i:
  let
    inherit (i.migration) hosts network;
    address = s: allAssignments.${s}.${network}.ipv4.address;
  in
  {
    home = head hosts == here;
    address = address here;
    peer = address (head (filter (s: s != here) hosts));
  };

  atHome = i: i.migration.enable && (migrationSide i).home;
  away = i: i.migration.enable && !(migrationSide i).home;
  hostFDBs = i: filter (net: net.hostFDB != null) (attrValues i.networks);
  migratable = filterAttrs (_: i: i.migration.enable) cfg.instances;
  peers = unique (mapAttrsToList (_: i: (migrationSide i).peer) migratable);
  servesRequests = cfg.requestPort != null && migratable != { };
  # With `preferAway`, the standby away from home asks home to send the guest over
  asksForGuest = i: away i && i.migration.preferAway;

  netOpts = with lib.types; {
    options.hostFDB = mkOpt' (nullOr str) null
      ("Device to give the guest's MAC as a static FDB entry (`self`) while the guest runs on " +
      "this host. A NIC's embedded switch otherwise keeps frames from its SR-IOV VFs to that " +
      "MAC off the PF, where the bridge is.");
  };

  vmOpts = with lib.types; { config, ... }: {
    options = {
      migration = {
        enable = mkBoolOpt' false
          ("Whether the VM can live-migrate between this host and a peer with the same VM " +
          "definition. Whichever host isn't running it may wait for it in QEMU's incoming mode; " +
          "`vmctl migrate <vm>` pushes the running guest there.");
        hosts = mkOpt' (listOf str) [ ]
          ("The two systems (`system.name`) the VM migrates between, both of which define it. " +
          "The first is its home, the only one that boots it afresh; elsewhere it only arrives " +
          "by migration, and stopping it there migrates it home.");
        network = mkOpt' str "hi" "Assignment whose IPv4 addresses the hosts migrate over.";
        port = mkOpt' port null "TCP port for migrations, the same on both hosts.";
        multifdChannels = mkOpt' (nullOr ints.positive) null
          ("Number of parallel TCP connections for migrations (QEMU's multifd), the same on " +
          "both hosts; null for a single one.");
        preferAway = mkBoolOpt' false
          ("Whether the guest should run on the peer whenever it's up. While the peer's standby " +
          "waits, it asks home to send the guest over every minute (needs `my.vms.requestPort`), " +
          "and home migrates it if it's running there. Stopping the VM on the peer keeps the " +
          "guest home until the peer next starts it.");
      };

      networks = mkOption {
        type = attrsOf (submoduleWith { modules = [ netOpts ]; });
      };
    };

    config = {
      vmctlConfig = {
        home = !(away config);
        migration =
          if config.migration.enable then {
            inherit (migrationSide config) address peer;
            inherit (config.migration) port multifdChannels preferAway;
            inherit (cfg) requestPort;
          } else null;
        fdb = map (net: { dev = net.hostFDB; inherit (net) mac; }) (hostFDBs config);
      };

      # Wait for the guest to migrate in, unless this is its home and it isn't away; `vmctl listen`
      # sets up the migration and starts listening once QEMU is up
      startScript = mkIf config.migration.enable {
        prelude = ''
          incoming=()
          if ${if atHome config then ''[ -e "$STATE_DIRECTORY"/away ]'' else "true"}; then
            incoming=(-incoming defer)
          fi
        '';
        extraArgs = [ ''"''${incoming[@]}"'' ];
      };
    };
  };

  # Migrations need the network up, including while stopping at shutdown. Away from home, stopping
  # migrates the guest home first, and suspending stops the VM.
  mkVMService = n: i: mkIf i.migration.enable {
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    conflicts = optional (away i) "sleep.target";
    before = optional (away i) "sleep.target";

    serviceConfig = {
      ExecStop = "${vmctl}/bin/vmctl stop ${n}";
      TimeoutStopSec = mkIf (away i) (i.cleanShutdown.timeout + 10 + 300);
    };

    postStart = mkAfter "${vmctl}/bin/vmctl listen ${n}";
  };

  # Away from home, the VM stopped before suspending; wait for the guest again on resume. Starting
  # `vm@` directly from the sleep transaction would conflict with stopping it.
  mkResumeService = n: i:
  let
    targets = [ "suspend.target" "hibernate.target" "hybrid-sleep.target" "suspend-then-hibernate.target" ];
  in
  mkIf (away i && i.autoStart) {
    description = "Restart VM '${n}' after resuming";
    after = targets;
    wantedBy = targets;

    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${config.systemd.package}/bin/systemctl start --no-block vm@${n}.service";
    };
  };

  # Once the guest runs here, clears the away marker (at home) and adds its FDB entries; those go
  # when the VM stops or restarts into standby. Away from home with `preferAway`, it asks home for
  # the guest while waiting.
  mkArrivalService = n: i: mkIf (atHome i || hostFDBs i != [ ] || asksForGuest i) {
    description = "Note when VM '${n}' runs here";
    after = [ "vm@${n}.service" ];
    bindsTo = [ "vm@${n}.service" ];
    # Also wanted by the VM's target, so activation starts it for a VM that's already running
    wantedBy = [ "vm@${n}.service" ] ++ optional i.autoStart "machines.target";
    # Restarting would drop the FDB entries until the guest is seen running again
    restartIfChanged = false;

    serviceConfig = {
      RemainAfterExit = true;
      ExecStart = "${vmctl}/bin/vmctl await-arrival ${n}";
      ExecStop = "${vmctl}/bin/vmctl depart ${n}";
    };
  };
  # One connection, and one `vmctl serve`, per request from a peer; the request names the VM
  requestSocket = {
    description = "Requests about VMs from migration peers";
    wantedBy = [ "sockets.target" ];

    socketConfig = {
      ListenStream = toString cfg.requestPort;
      Accept = true;
    };
  };

  requestService = {
    description = "Request about VMs from a migration peer";
    # A restart would interrupt a migration in progress
    restartIfChanged = false;

    serviceConfig = {
      ExecStart = "${vmctl}/bin/vmctl serve";
      StandardInput = "socket";
      StandardOutput = "journal";
      StandardError = "journal";
    };
  };
in
{
  options.my.vms = with lib.types; {
    instances = mkOption {
      type = attrsOf (submodule vmOpts);
    };

    requestPort = mkOpt' (nullOr port) null
      ("TCP port on which this host answers its migration peers' requests about VMs (`vmctl " +
      "serve`), such as `vmctl pull` asking for a guest; the same on both hosts. Null for none.");
  };

  config = mkIf (cfg.instances != { }) {
    assertions = [
      {
        assertion = all
          (i: length i.migration.hosts == 2 && elem here i.migration.hosts)
          (attrValues migratable);
        message = "Migratable VMs need `migration.hosts`: this system and one peer";
      }
      {
        assertion = all (i: i.migration.preferAway -> cfg.requestPort != null)
          (attrValues migratable);
        message = "VMs with `migration.preferAway` need `my.vms.requestPort`";
      }
    ];

    # Incoming migrations and requests come from the peers
    my.firewall.extraRules = concatStringsSep "\n" (mapAttrsToList (n: i: ''
      table inet filter {
        chain input {
          ip saddr ${(migrationSide i).peer} tcp dport ${toString i.migration.port} accept
        }
      }
    '') migratable ++ optional servesRequests ''
      table inet filter {
        chain input {
          ip saddr { ${concatStringsSep ", " peers} } tcp dport ${toString cfg.requestPort} accept
        }
      }
    '');

    systemd.services = mkMerge (mapAttrsToList (n: i: {
      "vm@${n}" = mkVMService n i;
      "vm-resume-${n}" = mkResumeService n i;
      "vm-arrival-${n}" = mkArrivalService n i;
    }) cfg.instances ++ [
      { "vmctl@" = mkIf servesRequests requestService; }
    ]);

    systemd.sockets.vmctl = mkIf servesRequests requestSocket;
  };
}
