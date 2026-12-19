{ pkgs, inputs }:
# Firmware and configuration for the OpenWrt boxes. They are not NixOS and are not deployed by this
# flake: images are flashed by hand (see the box's docs page) and configuration is applied over SSH
# (see `docs/openwrt-config.md`).
#
# Baking packages into the image is the only reliable way to have them: OpenWrt's package server
# keeps just the current build of each feed, so a box installing packages at runtime is broken as
# soon as the feed moves on from the firmware it is running.
let
  inherit (inputs) openwrt-feeds;

  config = import ./config {
    inherit (pkgs) lib;
    inherit pkgs;
    rev = inputs.self.shortRev or inputs.self.dirtyShortRev or "unknown";
  };

  # Fallback to the release branch. Snapshot tracks OpenWrt main, which is where the rtl930x target
  # is actually being developed; the release runs a much older kernel. Both are pinned by
  # `openwrt-feeds`, so neither moves until that input is updated.
  release = "25.12.5";

  mkImage = args: openwrt-feeds.lib.build ({
    inherit pkgs;
    files = ./files;
  } // args);

  # fergal, the 8-port SFP+ switch (XikeStor SKS8300-8X, board-branded ONTi ONT-S508CL-8S)
  fergal = {
    target = "realtek";
    variant = "rtl930x";
    profile = "xikestor_sks8300-8x";
    packages = [
      "luci"
      "ip-full"
      "ip-bridge"
      "ethtool-full"
      "prometheus-node-exporter-lua"
      "prometheus-node-exporter-lua-ethtool"
      "prometheus-node-exporter-lua-hwmon"
      "prometheus-node-exporter-lua-netstat"
      "prometheus-node-exporter-lua-openwrt"
    ];
  };
in
{
  openwrt-fergal = mkImage (fergal // {
    release = "snapshot";
    # The release feeds do not provide this LuCI app.
    packages = fergal.packages ++ [ "luci-app-sfp-info" ];
  });
  openwrt-fergal-release = mkImage (fergal // { inherit release; });

  # Configuration applied at runtime, including to boxes whose firmware isn't built here
  openwrt-config-fergal = config.mkConfig "fergal" [ ./fergal/config.nix ];
  openwrt-config-wave = config.mkConfig "wave" [ ./wave/config.nix ];
}
