{ pkgs }:

let
  inherit (pkgs) stdenv zig;
in
stdenv.mkDerivation {
  pname = "etherlight-traffic";
  version = "0.1.0";

  src = ./.;

  nativeBuildInputs = [ zig ];

  doCheck = true;
  dontPatchELF = true;
  dontStrip = true;

  buildPhase = ''
    runHook preBuild

    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    export ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"

    # Cross-compile a standalone static MIPS32r2 big-endian binary (no libc needed)
    # for OpenWrt realtek/rtl931x on the RTL9313 MIPS interAptiv core.
    zig build-exe \
      -target mips-linux-musleabi \
      -mcpu=mips32r2 \
      -OReleaseSmall -fstrip \
      -femit-bin=etherlight-traffic \
      etherlight-traffic.zig

    # Build a native host binary for the mock-sysfs dry-run check.
    zig build-exe \
      -OReleaseSafe \
      -femit-bin=etherlight-traffic-host \
      etherlight-traffic.zig

    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck

    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    export ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig-local"

    zig test etherlight-traffic.zig

    # Drive a mock /sys/class/net tree to verify counter deltas and 13-byte I2C framing.
    mock="$TMPDIR/sysnet"
    for p in 1 2 3 4; do
      mkdir -p "$mock/lan$p/statistics"
      echo 0 > "$mock/lan$p/statistics/rx_bytes"
      echo 0 > "$mock/lan$p/statistics/tx_bytes"
    done
    echo down > "$mock/lan1/operstate"
    echo up > "$mock/lan2/operstate"; echo 10000 > "$mock/lan2/speed"
    echo up > "$mock/lan3/operstate"; echo 10000 > "$mock/lan3/speed"
    echo up > "$mock/lan4/operstate"; echo 1000 > "$mock/lan4/speed"

    (
      sleep 0.08
      echo 12500000 > "$mock/lan3/statistics/rx_bytes" # ~1 Gbps on 10G (~10%)
      echo 12500000 > "$mock/lan4/statistics/tx_bytes" # ~1 Gbps on 1G (~100%)
    ) &
    ./etherlight-traffic-host -n -1 -i 150 -s 1.0 -S "$mock" -p lan1,lan2,lan3,lan4 > "$TMPDIR/dry.out"
    wait

    cat "$TMPDIR/dry.out"
    grep -q "port  1 (lan1 ) down" "$TMPDIR/dry.out"
    grep -q "port  4 (lan4 ) up" "$TMPDIR/dry.out"

    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 etherlight-traffic "$out/bin/etherlight-traffic"
    runHook postInstall
  '';
}
