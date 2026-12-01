# Linters of the `lint` CI job and of the optional pre-commit hook.
# Each linter is a script that checks the repository tree in the current directory.
# A new linter needs an entry in the `lint` job matrix of ../.github/workflows/test.yml,
# the `ci-workflows` check fails otherwise.
{ pkgs, src }:
let
  inherit (pkgs) lib;

  linters = {
    # Workflow syntax, expressions and `run:` scripts (via shellcheck and pyflakes)
    actionlint = {
      runtimeInputs = [ pkgs.actionlint ];
      # Explicit files, as actionlint otherwise requires a git repository
      text = "actionlint .github/workflows/*.yml";
    };
    # Unused Nix bindings and arguments. Mark intentionally unused ones
    # with `# deadnix: skip`.
    deadnix = {
      runtimeInputs = [ pkgs.deadnix ];
      text = "deadnix --fail .";
    };
    # All `*.sh` files and extensionless files with a bash or nix-shell shebang
    shellcheck = {
      runtimeInputs = with pkgs; [ shellcheck findutils gnugrep ];
      text = ''
        failed=0
        while IFS= read -r -d "" path; do
          # Run from the file's directory so that shellcheck can follow sourced
          # files (`--external-sources`)
          if ! (cd "''${path%/*}" && shellcheck --external-sources --shell bash "''${path##*/}"); then
            echo "shellcheck failed: $path"
            failed=1
          fi
        done < <(
          find . -type f ! -path './.git/*' -name '*.sh' -print0
          find . -type f ! -path './.git/*' ! -name '*.*' \
            -exec grep -lZP '\A^#! */usr/bin/env (?:nix-shell|bash)' {} +
        )
        exit "$failed"
      '';
    };
    # Nix antipatterns, configured in ../statix.toml
    statix = {
      runtimeInputs = [ pkgs.statix ];
      text = "statix check .";
    };
    # Security issues in GitHub Actions workflows. Audits that query GitHub are
    # disabled, as the check runs without network access.
    zizmor = {
      runtimeInputs = [ pkgs.zizmor ];
      text = "zizmor --offline --no-progress .";
    };
  };

  scripts = lib.mapAttrs (name: linter:
    pkgs.writeShellApplication (linter // { name = "bitcoinix-lint-${name}"; })
  ) linters;
in rec {
  # The flake checks, one per linter
  checks = lib.mapAttrs (name: script:
    pkgs.runCommand "bitcoinix-lint-${name}" {} ''
      cd ${src}
      ${lib.getExe script}
      touch "$out"
    ''
  ) scripts;

  # Fails if any linter fails. Build with `--keep-going` to run all of them.
  all = pkgs.linkFarm "bitcoinix-lint" checks;

  # The linter packages, for the dev shell
  packages = lib.unique (lib.concatMap (linter: linter.runtimeInputs) (lib.attrValues linters));

  # Checks the whole staged tree, i.e. the tree to be committed, with all linters.
  # Install it with `nix build --out-link "$(git rev-parse --git-path hooks/pre-commit)"
  # .#pre-commit-hook` (see ../dev/README.md). The installed hook runs the linters of the
  # checkout it was built from, so a checkout of untrusted code can't change them.
  pre-commit-hook = let
    app = pkgs.writeShellApplication {
      name = "bitcoinix-pre-commit";
      runtimeInputs = [ pkgs.git pkgs.coreutils ];
      text = ''
        tree=$(mktemp -d)
        log=$(mktemp)
        trap 'rm -rf "$tree" "$log"' EXIT
        # Honors GIT_INDEX_FILE, which `git commit <paths>` and `git commit -a` set
        git checkout-index --all --prefix="$tree/"
        cd "$tree"

        if [[ -e test/lint.nix && $(sha256sum < test/lint.nix) != "${
          builtins.hashFile "sha256" ./lint.nix}  -" ]]; then
          echo "bitcoinix pre-commit: test/lint.nix differs from the installed hook. Reinstall it, see dev/README.md." >&2
        fi

        # Show a linter's output only if it fails, so that a passing hook prints
        # nothing (zizmor always logs its progress and a summary)
        failed=()
        ${lib.concatMapStrings (name: ''
          if ! ${lib.getExe scripts.${name}} >"$log" 2>&1; then
            cat "$log" >&2
            failed+=(${name})
          fi
        '') (lib.attrNames scripts)}
        if (( ''${#failed[@]} )); then
          echo "bitcoinix pre-commit: failed linters: ''${failed[*]}" >&2
          echo "Fix the staged files, or skip the hook with \`git commit --no-verify\`." >&2
          exit 1
        fi
      '';
    };
  # A single file, so that the hook can be a link to it
  in pkgs.writeShellScript "bitcoinix-pre-commit-hook" ''
    exec ${lib.getExe app} "$@"
  '';
}
