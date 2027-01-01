{
  lib,
  rustPlatform,
  pkg-config,
  qt6,
  m3shapes,
  wlr-randr,
  symlinkJoin,
  writeShellScriptBin,
  material-symbols,
  version ? "0-unstable",
}: let
  qtCombined = symlinkJoin {
    name = "qt6-combined";
    paths = [
      qt6.qtbase
      qt6.qtdeclarative
      qt6.qtshadertools
    ];
  };

  qmakeWrapper = writeShellScriptBin "qmake" ''
    if [ "$1" = "-query" ]; then
      case "$2" in
        QT_INSTALL_LIBS|QT_HOST_LIBS) echo "${qtCombined}/lib"; exit 0 ;;
        QT_INSTALL_HEADERS|QT_HOST_HEADERS) echo "${qtCombined}/include"; exit 0 ;;
        QT_INSTALL_PREFIX|QT_HOST_PREFIX) echo "${qtCombined}"; exit 0 ;;
        QT_INSTALL_PLUGINS|QT_HOST_PLUGINS) echo "${qtCombined}/lib/qt-6/plugins"; exit 0 ;;
        QT_INSTALL_LIBEXECS|QT_HOST_LIBEXECS|QT_INSTALL_LIBEXECS/get|QT_HOST_LIBEXECS/get) echo "${qtCombined}/libexec"; exit 0 ;;
        QT_INSTALL_BINS|QT_HOST_BINS|QT_INSTALL_BINS/get|QT_HOST_BINS/get) echo "${qtCombined}/bin"; exit 0 ;;
      esac
    fi
    exec ${qt6.qtbase}/bin/qmake "$@"
  '';
in
rustPlatform.buildRustPackage {
  pname = "astra-airlock";
  inherit version;

  src = lib.fileset.toSource {
    root = ./..;
    fileset = lib.fileset.unions [
      ../Cargo.toml
      ../Cargo.lock
      ../shell.qml
      ../crates
      ../native
      ../assets
      ../components
      ../modules
      ../services
      ../LICENSE
    ];
  };

  cargoLock = {
    lockFile = ../Cargo.lock;
  };

  env.AIRLOCK_VERSION = version;

  nativeBuildInputs = [
    pkg-config
    qt6.qtshadertools
    qt6.wrapQtAppsHook
  ];

  buildInputs = [
    qt6.qtbase
    qt6.qtdeclarative
    qt6.qtshadertools
    qt6.qtwayland
    m3shapes
  ];

  preBuild = ''
    mkdir -p .qmake-bin
    ln -sf "${qmakeWrapper}/bin/qmake" .qmake-bin/qmake
    ln -sf "${qmakeWrapper}/bin/qmake" .qmake-bin/qmake6
    export PATH="$(pwd)/.qmake-bin:$PATH"
    export QMAKE="$(pwd)/.qmake-bin/qmake"
    export QT_INSTALL_LIBS="${qtCombined}/lib"
    export QT_INSTALL_HEADERS="${qtCombined}/include"
    export QT_INSTALL_PREFIX="${qtCombined}"
    export QT_HOST_LIBEXECS="${qtCombined}/libexec"
    export QT_INSTALL_LIBEXECS="${qtCombined}/libexec"
  '';

  postPatch = ''
    cp "${material-symbols}/share/fonts/truetype/MaterialSymbolsRounded[FILL,GRAD,opsz,wght].ttf" \
      assets/fonts/MaterialSymbolsRounded.ttf
  '';

  qtWrapperArgs = [
    "--prefix" "PATH" ":" (lib.makeBinPath [ wlr-randr ])
  ];

  meta = {
    description = "A Rust/Qt6 frontend for greetd matching Caelestia's M3 design";
    homepage = "https://github.com/AstraSuite/Airlock";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "astra-airlock";
  };
}
