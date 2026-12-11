pkgs: python3:
let
  inherit (pkgs) lib;
in
{
  # TODO-EXTERNAL: Remove the pyln-proto override once nixos-unstable builds
  # pyln-proto against bitstring < 5 (NixOS/nixpkgs#601051) or pyln-proto supports
  # bitstring 5 (ElementsProject/lightning#9834). bitstring 5.0.0 removed
  # `ConstBitStream`, which pyln-proto 26.06.10 uses, and bitstring 4.4.0 lacks the
  # bitstring 5 API. pyln-client and the Python clightning plugins depend on it.
  # Composed with the `packageOverrides` that `python3` may already have.
  nbPython3Packages = (python3.override (old: {
    packageOverrides = lib.composeExtensions (old.packageOverrides or (_: _: { })) (self: super: let
      isBitstring5 = pkg: (pkg.pname or "") == "bitstring" && lib.versionAtLeast pkg.version "5";
      # Core Lightning pins bitstring 4.4.0 in its `uv.lock`.
      bitstring = super.bitstring.overridePythonAttrs (_: rec {
        version = "4.4.0";
        src = pkgs.fetchFromGitHub {
          owner = "scott-griffiths";
          repo = "bitstring";
          tag = version;
          hash = "sha256-6AHmQ8l22qJEcXdSstpehRogSBmAEVlB/Yhr44hGvuc=";
        };
        # tibs is only used with `BITSTRING_USE_RUST_CORE=1`, and nixpkgs has no
        # tibs < 0.6. The default bitarray core is used instead.
        pythonRemoveDeps = [ "tibs" ];
        dependencies = [ self.bitarray ];
      });
    in {
      # Only for the pyln-proto versions known to need bitstring < 5, and only while
      # nixpkgs builds them against bitstring >= 5
      pyln-proto = if lib.versionAtLeast "26.06.10" super.pyln-proto.version
                      && lib.any isBitstring5 super.pyln-proto.dependencies
        then super.pyln-proto.overridePythonAttrs (old: {
          dependencies = map (pkg: if isBitstring5 pkg then bitstring else pkg) old.dependencies;
        })
        else super.pyln-proto;
    });
  })).pkgs;

  # Re-enable `hwi`, which is unaffected by `CVE-2024-23342` because it doesn't
  # use python pkg `ecdsa` for signing. It no longer evaluates in nixpkgs after
  # `ecdsa` was tagged with this CVE.
  nbPython3PackagesWithUnlockedEcdsa = let
    python3PackagesWithUnlockedEcdsa = (python3.override {
      packageOverrides = _: super: {
        ecdsa = super.ecdsa.overrideAttrs (old: {
          meta = old.meta // {
            knownVulnerabilities = builtins.filter (x: x != "CVE-2024-23342") old.meta.knownVulnerabilities;
          };
        });
      };
    }).pkgs;
  in {
    hwi = with python3PackagesWithUnlockedEcdsa; toPythonApplication hwi;
  };
}
