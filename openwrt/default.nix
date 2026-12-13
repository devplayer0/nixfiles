{ pkgs, inputs }:
# Firmware for the OpenWrt boxes. They are not NixOS and are not deployed by this flake - these
# outputs only build a sysupgrade image, which is then flashed by hand (see the box's docs page).
#
# Baking packages into the image is the only reliable way to have them: OpenWrt's package server
# keeps just the current build of each feed, so a box installing packages at runtime is broken as
# soon as the feed moves on from the firmware it is running.
let
  inherit (inputs) openwrt-feeds;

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

  # brian, the 8-port 10G PoE++ + 2-port SFP+ switch (Ubiquiti USW-Pro-XG-8-PoE).
  # Upstream profile `ubnt_usw-pro-xg-8-poe` is only on `snapshot` (`realtek/rtl931x`), and already
  # includes `rtl826x-firmware`, `kmod-hwmon-adt7475`, and `kmod-pse-realtek-mcu-i2c` in its
  # `device_packages`.
  etherlight-traffic = import ./brian/etherlight-traffic { inherit pkgs; };

  openwrt-brian-files = pkgs.runCommand "openwrt-brian-files" { } ''
    # Layered over the files every image gets
    mkdir -p "$out/usr/sbin"
    cp -r ${./files}/. ${./brian/files}/. "$out/"
    chmod -R u+w "$out"
    chmod 755 "$out/etc/init.d/adt747x-fancontrol" "$out/etc/init.d/etherlight-traffic"
    install -m755 ${etherlight-traffic}/bin/etherlight-traffic "$out/usr/sbin/etherlight-traffic"
  '';

  brian = {
    target = "realtek";
    variant = "rtl931x";
    profile = "ubnt_usw-pro-xg-8-poe";
    packages = [
      "luci"
      "luci-app-sfp-info"
      "ip-full"
      "ip-bridge"
      "ethtool-full"
      "ustp"
      "kmod-bonding"
      "lm-sensors"
      "i2c-tools"
      "uboot-envtools"
    ];
    files = openwrt-brian-files;
    # `nix-openwrt-imagebuilder` copies `files` with `cp -r --no-preserve=all`, stripping `+x`.
    postConfigure = ''
      chmod 755 \
        files/etc/init.d/adt747x-fancontrol \
        files/etc/init.d/etherlight-traffic \
        files/usr/sbin/etherlight-traffic
    '';
  };
in
{
  openwrt-fergal = mkImage (fergal // {
    release = "snapshot";
    # The release feeds do not provide this LuCI app.
    packages = fergal.packages ++ [ "luci-app-sfp-info" ];
  });
  openwrt-fergal-release = mkImage (fergal // { inherit release; });

  openwrt-brian = mkImage (brian // { release = "snapshot"; });
  inherit openwrt-brian-files;
}
