python3:
{
  nbPython3Packages = python3.pkgs.overrideScope (_: super: {
    # `trezor` depends on it. It requires flit-core < 4 to build, but nixpkgs
    # has 4.2 as the default. Older nixpkgs revisions, which
    # `useVersionLockedPkgs = false` allows, have only flit-core 3.
    # TODO-EXTERNAL: Remove this override once nixos-unstable has
    # https://github.com/NixOS/nixpkgs/pull/607741
    construct-classes = let
      pkg = super.construct-classes;
    in
      if super ? flit-core_3 && (pkg.override.__functionArgs or {}) ? flit-core
      then pkg.override { flit-core = super.flit-core_3; }
      else pkg;
  });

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
