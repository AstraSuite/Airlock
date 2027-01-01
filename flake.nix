{
  description = "A clean M3 Rust/Qt6 frontend for greetd";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    m3shapes = {
      url = "github:soramanew/m3shapes";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    ...
  } @ inputs: let
    systems = ["x86_64-linux" "aarch64-linux"];
    forAllSystems = fn:
      nixpkgs.lib.genAttrs systems (
        system: fn nixpkgs.legacyPackages.${system}
      );

    # Derive a dev version (0.0.YYYYMMDD) from flake metadata so
    # nix/default.nix never carries a stale hardcoded release number.
    version = let
      date = builtins.substring 0 8 (self.lastModifiedDate or "19700101");
    in "0.0.${date}";
  in {
    formatter = forAllSystems (pkgs: pkgs.alejandra);

    overlays.default = _final: prev: {
      astra-airlock = prev.callPackage ./nix {
        inherit version;
        m3shapes = inputs.m3shapes.packages.${prev.stdenv.hostPlatform.system}.default;
      };
    };

    packages = forAllSystems (pkgs: rec {
      astra-airlock = pkgs.callPackage ./nix {
        inherit version;
        m3shapes = inputs.m3shapes.packages.${pkgs.stdenv.hostPlatform.system}.default;
      };
      default = astra-airlock;
    });

    devShells = forAllSystems (pkgs: let
      airlockPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.astra-airlock;
    in {
      default = pkgs.mkShell {
        inputsFrom = [airlockPkg];
        packages = with pkgs; [
          cargo
          rustc
          cage
          greetd
          git
        ];
      };
    });

    nixosModules.default = {
      config,
      lib,
      pkgs,
      ...
    }: let
      cfg = config.services.greetd.astraAirlock;
    in {
      options.services.greetd.astraAirlock = {
        enable = lib.mkEnableOption "Airlock display manager frontend";
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage ./nix {
            inherit version;
            m3shapes = inputs.m3shapes.packages.${pkgs.stdenv.hostPlatform.system}.default;
          };
          description = "The astra-airlock package to use.";
        };
        compositor = lib.mkOption {
          type = lib.types.enum ["cage" "hyprland"];
          default = "cage";
          description = "The Wayland compositor to run the greeter in.";
        };
      };

      config = lib.mkIf cfg.enable {
        services.greetd = {
          enable = true;
          settings = {
            default_session = {
              command =
                if cfg.compositor == "cage"
                then "${pkgs.cage}/bin/cage -s -- ${cfg.package}/bin/astra-airlock >/dev/null 2>&1"
                else "${pkgs.hyprland}/bin/Hyprland >/dev/null 2>&1";
              user = "greeter";
            };
          };
        };

        systemd.tmpfiles.rules = [
          "d /var/cache/astra-airlock 0755 greeter greeter -"
        ];
      };
    };
  };
}
