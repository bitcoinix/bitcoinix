{
  description = ''
    A collection of Nix packages and NixOS modules for easily
    installing full-featured Bitcoin nodes with an emphasis on security.
  '';

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    extra-container = {
      url = "github:extra-container/extra-container/v1.0.1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };
  };

  outputs = { self, nixpkgs, flake-utils, ... }:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        # Only these 64-bit Linux platforms are supported and tested.
      ];

      test = import ./test/tests.nix nixpkgs.lib self.nixosModules.default;
    in {
      lib = {
        mkNbPkgs = {
          system
          , pkgs ? nixpkgs.legacyPackages.${system}
        }:
          import ./pkgs { inherit pkgs; };

        test = {
          inherit (test) scenarios;
        };

        inherit supportedSystems;
      };

      overlays.default = final: _: let
        nbPkgs = self.lib.mkNbPkgs { inherit (final) system; pkgs = final; };
      in removeAttrs nbPkgs [ "pinned" "krops" ];

      nixosModules.default = { config, pkgs, lib, ... }: {
        # The declaration file of the options below, otherwise it's the importing file
        _file = ./flake.nix;
        imports = [ ./modules/modules.nix ];

        options = with lib; {
          nix-bitcoin.useVersionLockedPkgs = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Use the nixpkgs version locked by this flake for `nix-bitcoin.pkgs`.
              Only relevant if you are using a nixpkgs version for evaluating your system
              that differs from the one that is locked by this flake (via input `nixpkgs`).
              If this is the case, enabling this option uses the tested package set
              for bitcoinix services, unless you override this flake's nixpkgs input
              (for example with `bitcoinix.inputs.nixpkgs.follows`).
              The downsides are increased evaluation times and increased system
              closure size. The system's nixpkgs.overlays and nixpkgs.config do
              not apply to these pinned packages. System evaluation requires
              unstable nixpkgs regardless of this option.

              If `false`, the default system pkgs are used. Use an unstable nixpkgs
              for your system; release branches are not supported.
              All nixpkgs service packages then follow your system's pin, including
              lnd and clightning. Review their versions before updating: downgrades
              may be incompatible with existing databases.
            '';
          };
        };

        config = {
          nix-bitcoin.revision = lib.mkDefault (self.rev or self.dirtyRev or null);

          nix-bitcoin.pkgs =
            if config.nix-bitcoin.useVersionLockedPkgs
            then (self.lib.mkNbPkgs { inherit (pkgs.stdenv.hostPlatform) system; }).modulesPkgs
            else (self.lib.mkNbPkgs { inherit (pkgs.stdenv.hostPlatform) system; inherit pkgs; }).modulesPkgs;
        };
      };

      templates.default = {
        description = "Basic node template";
        path = ./examples/flakes;
      };

    } // (flake-utils.lib.eachSystem supportedSystems (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        nbPkgs = self.lib.mkNbPkgs { inherit system pkgs; };
        lint = import ./test/lint.nix { inherit pkgs; src = self; };
      in rec {
        checks = {
          ci-workflows = pkgs.runCommand "nix-bitcoin-ci-workflows" {
            nativeBuildInputs = [ pkgs.bash pkgs.coreutils
              (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
          } ''
            python ${./test/ci/workflow-tests.py} ${./.github/workflows/test.yml} ${./test/ci} \
              ${pkgs.writeText "linters.json" (builtins.toJSON (builtins.attrNames lint.checks))}
            touch "$out"
          '';

          module-config = import ./test/configuration.nix {
            inherit pkgs;
            nixBitcoinModule = self.nixosModules.default;
          };
          address-parsers = import ./test/address-parsers.nix { inherit pkgs; };
          shellcheck-services-missing-command = pkgs.testers.testBuildFailure' {
            drv = (pkgs.nixos ./test/shellcheck-services-missing-command.nix).config.test.shellcheckServices.runShellcheck;
            expectedBuilderExitCode = 2;
            expectedBuilderLogEntries = [ "/bin/missing-post-start: No such file or directory" ];
          };
          test-runner = pkgs.runCommand "nix-bitcoin-test-runner" {
            nativeBuildInputs = [ pkgs.python3 ];
          } ''
            python ${./test/runner-tests.py} ${pkgs.writeText "test-suite.py" (import ./test/lib/test-script.nix)} \
              ${./test/upgrade.py}
            touch "$out"
          '';
          lnd-macaroon-filters = pkgs.runCommand "nix-bitcoin-lnd-macaroon-filters" {
            nativeBuildInputs = [ pkgs.python3 pkgs.jq ];
          } ''
            python ${./test/lnd-macaroon-filters-tests.py} ${./modules/lnd-macaroons}
            touch "$out"
          '';
          docs-tools = pkgs.runCommand "nix-bitcoin-docs-tools" {
            nativeBuildInputs = [ pkgs.python3 pkgs.git pkgs.mdbook ];
          } ''
            HOME=$TMPDIR python ${./test/docs-site-tests.py} ${./helper/docs}
            touch "$out"
          '';
          docs-options = legacyPackages.docsOptions;
          cve-tools = pkgs.runCommand "nix-bitcoin-cve-tools" {
            nativeBuildInputs = [ pkgs.python3 ];
          } ''
            python ${./test/ci/cve-tests.py} ${./test/ci}
            touch "$out"
          '';
        }
        # One check per linter, see ./test/lint.nix
        // lint.checks;

        packages = flake-utils.lib.flattenTree (removeAttrs nbPkgs [
          "fetchNodeModules"
          "krops"
          "modulesPkgs"
          "pinned"
          "nbPython3Packages"
        ]) // {
          inherit (import ./examples/qemu-vm/minimal-vm.nix self pkgs system)
            # A simple demo VM.
            # See ./examples/flakes/flake.nix on how to use bitcoinix with flakes.
            runVM
            vm;
        };

        # Allow accessing the whole nested `nbPkgs` attrset (including `modulesPkgs`)
        # via this flake.
        # `packages` is not allowed to contain nested pkgs attrsets.
        legacyPackages =
          nbPkgs //
          (test.pkgs self pkgs) //
          {
            extra-container = self.inputs.extra-container.packages.${system}.default;

            # All linters, and the optional pre-commit hook. See ./test/lint.nix
            lint = lint.all;
            inherit (lint) pre-commit-hook;

            ciTestInfo = import ./test/ci/test-info.nix pkgs legacyPackages.instantiateTests;

            # The option list of docs/options.md, inserted by helper/docs/build.py
            docsOptions = import ./helper/docs/options.nix {
              inherit pkgs;
              nixosModule = self.nixosModules.default;
              rev = self.rev or null;
            };
          };

        apps = rec {
          default = vm;

          # Run a basic bitcoinix node in a VM
          vm = {
            type = "app";
            program = toString packages.runVM;
          };
        };

        devShells.default = import ./dev/dev-env/dev-shell.nix {
          inherit pkgs;
          inherit (lint) packages;
        };
      }
    ));
}
