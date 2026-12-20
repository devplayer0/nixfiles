{ pkgs }:
let
  inherit (builtins) readFile replaceStrings;
in
pkgs.writers.writePython3Bin "vmctl"
  { libraries = [ pkgs.python3Packages.qemu ]; }
  (replaceStrings
    [ "@socat@" "@iproute2@" ]
    [ "${pkgs.socat}" "${pkgs.iproute2}" ]
    (readFile ./vmctl.py))
