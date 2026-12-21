{ lib, rustPlatform, clightning, unzip }:

let
  commonAttrs = {
    inherit (clightning) src;
    cargoHash = "sha256-9XUW3exDOJ2WrtMXQysOI1R+jl6unLPHAO4pox8wUoA=";

    depsExtraArgs = {
      nativeBuildInputs = [ unzip ];
      # Vendor the Cargo workspace without running CLN's configure script.
      dontConfigure = true;
    };
    nativeBuildInputs = [ unzip ];
  };
in
{
  clnrest = rustPlatform.buildRustPackage (finalAttrs: commonAttrs // {
    pname = "clnrest";
    version = "0.2.0"; # plugins/rest-plugin/Cargo.toml

    # Build and test only this plugin, not the other CLN workspace members.
    cargoBuildFlags = [ "--package" "clnrest" ];
    cargoTestFlags = [ "--package" "clnrest" ];

    passthru.path = lib.getExe finalAttrs.finalPackage;

    meta = with lib; {
      description = "REST plugin for Core Lightning";
      homepage = "https://github.com/ElementsProject/lightning/tree/master/plugins/rest-plugin";
      license = licenses.mit;
      mainProgram = "clnrest";
    };
  });

  currencyrate = rustPlatform.buildRustPackage (finalAttrs: commonAttrs // {
    pname = "clightning-plugin-currencyrate";
    version = "0.1.0"; # plugins/currencyrate-plugin/Cargo.toml

    # Build and test only this plugin, not the other CLN workspace members.
    cargoBuildFlags = [ "--package" "cln-currencyrate" ];
    cargoTestFlags = [ "--package" "cln-currencyrate" ];

    passthru.path = lib.getExe finalAttrs.finalPackage;

    meta = {
      description = "Bitcoin currency conversion using multiple price sources";
      homepage = "https://github.com/ElementsProject/lightning/tree/master/plugins/currencyrate-plugin";
      license = lib.licenses.mit;
      platforms = lib.platforms.unix;
      mainProgram = "cln-currencyrate";
    };
  });
}
