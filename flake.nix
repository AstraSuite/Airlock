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
    forAllSystems = fn:
      nixpkgs.lib.genAttrs nixpkgs.lib.platforms.linux (
        system: fn nixpkgs.legacyPackages.${system}
      );
  in {
    formatter = forAllSystems (pkgs: pkgs.alejandra);

    packages = forAllSystems (pkgs: rec {
      astra-airlock = pkgs.callPackage ./nix {
        m3shapes = inputs.m3shapes.packages.${pkgs.stdenv.hostPlatform.system}.default;
        inherit (pkgs) symlinkJoin writeShellScriptBin material-symbols;
      };
      default = astra-airlock;
    });

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShell {
        packages = with pkgs; [
          cargo
          rustc
          pkg-config
          qt6.qtbase
          qt6.qtdeclarative
          qt6.qtshadertools
          cage
          greetd
        ];
      };
    });

    nixosModules.default = { config, lib, pkgs, ... }:
      with lib;
      let
        cfg = config.services.greetd.astraAirlock;
      in {
        options.services.greetd.astraAirlock = {
          enable = mkEnableOption "Airlock display manager frontend";
          package = mkOption {
            type = types.package;
            default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
            description = "The astra-airlock package to use.";
          };
          compositor = mkOption {
            type = types.enum [ "cage" "hyprland" ];
            default = "cage";
            description = "The Wayland compositor to run the greeter in.";
          };
        };

        config = mkIf cfg.enable {
          services.greetd = {
            enable = true;
            settings = {
              default_session = {
                command = if cfg.compositor == "cage" then
                  "${pkgs.cage}/bin/cage -s -- ${cfg.package}/bin/astra-airlock >/dev/null 2>&1"
                else
                  "${pkgs.hyprland}/bin/Hyprland >/dev/null 2>&1";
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
