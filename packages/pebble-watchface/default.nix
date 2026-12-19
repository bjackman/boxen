{
  lib,
  stdenvNoCC,
  fetchzip,
  autoPatchelfHook,
  stdenv,
  python3,
}:
let
  # Newer ones are listed at https://sdk.repebble.com/v1/files/sdk-core?channel=
  sdkVersion = "4.44";
  sdk = fetchzip {
    url = "https://sdk.repebble.com/releases/${sdkVersion}/sdk-core.tar.gz";
    hash = "sha256-b3/QO093O3zHIMIO0EP3Vp477901vsLi6zA7DHmWfSk=";
    stripRoot = false;
  };
  toolchain = stdenvNoCC.mkDerivation {
    pname = "pebble-toolchain";
    version = sdkVersion;
    src = fetchzip {
      url = "https://sdk.repebble.com/releases/${sdkVersion}/toolchain-linux-x86_64.tar.gz";
      hash = "sha256-DCbQ4sNJ42FMi9/WZvM9K5kdrF455rZ2DWTikBVjbSE=";
      stripRoot = false;
    };
    nativeBuildInputs = [ autoPatchelfHook ];
    buildInputs = [ stdenv.cc.cc.lib ];
    installPhase = ''
      cp -r toolchain-linux-x86_64/arm-none-eabi $out
    '';
    dontStrip = true;
  };
  python = python3.withPackages (ps: [
    ps.freetype-py
    ps.pypng
    ps.sh
  ]);
in
stdenvNoCC.mkDerivation {
  pname = "pebble-watchface";
  version = "1.0.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./wscript
      ./src
    ];
  };
  nativeBuildInputs = [
    python
    toolchain
  ];
  buildPhase = ''
    runHook preBuild
    # waf unpacks itself next to its script.
    cp -r --no-preserve=mode ${sdk}/sdk-core ../sdk-core
    python ../sdk-core/pebble/waf configure build
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm444 build/*.pbw $out/pebble-watchface.pbw
    runHook postInstall
  '';
  meta.platforms = [ "x86_64-linux" ];
}
