{
  nixos.modules = {
    common = ./common.nix;
    user = ./user.nix;
    build = ./build.nix;
    dynamic-motd = ./dynamic-motd.nix;
    tmproot = ./tmproot.nix;
    firewall = ./firewall.nix;
    server = ./server.nix;
    deploy-rs = ./deploy-rs.nix;
    secrets = ./secrets.nix;
    containers = ./containers.nix;
    vms = ./vms.nix;
    network = ./network.nix;
    pdns = ./pdns.nix;
    pocket-id = ./pocket-id;
    gui = ./gui;
    l2mesh = ./l2mesh.nix;
    bgp = ./bgp;
    borgthin = ./borgthin.nix;
    nvme = ./nvme;
    spdk = ./spdk.nix;
    librespeed = ./librespeed;
    paseo-relay = ./paseo-relay.nix;
    anubis = ./anubis.nix;
    monitoring = ./monitoring.nix;
    netboot = ./netboot;
  };
}
