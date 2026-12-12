{ lib, stdenv, kernel, kernelModuleMakeFlags }:

let
  kdir = "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build";
  modSubdir = "drivers/net/ethernet/intel/igc";
in
stdenv.mkDerivation {
  pname = "igc-wol";
  version = kernel.version;

  src = kernel.src;

  unpackPhase = ''
    runHook preUnpack
    tar -xf "$src" --wildcards --strip-components=1 "*/${modSubdir}"
    runHook postUnpack
  '';

  patches = [ ./igc-wol-allow-100mbps.patch ];

  hardeningDisable = [ "pic" "format" ];

  nativeBuildInputs = kernel.moduleBuildDependencies;

  enableParallelBuilding = true;

  buildPhase = ''
    runHook preBuild
    make -C ${kdir} M="$PWD/${modSubdir}" \
      ${lib.escapeShellArgs kernelModuleMakeFlags} \
      modules
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    make -C ${kdir} M="$PWD/${modSubdir}" \
      ${lib.escapeShellArgs kernelModuleMakeFlags} \
      DEPMOD=true \
      INSTALL_MOD_PATH="$out" \
      INSTALL_MOD_DIR=updates \
      modules_install

    mkdir -p "$out/etc/depmod.d"
    cat > "$out/etc/depmod.d/igc-wol.conf" <<'EOF'
    override igc * updates
    EOF
    runHook postInstall
  '';

  meta = {
    description = "Patched Intel igc driver allowing 100 Mbps in D3 for WoL";
    license = lib.licenses.gpl2Only;
    platforms = lib.platforms.linux;
  };
}
