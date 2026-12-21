{ config, lib, ... }:

let
  nbLib = config.nix-bitcoin.lib;
  # Before 0.2.3, these socket units copied a `BPFProgram` without `ingress` or
  # `egress` entries as an empty list, which went into their unit names
  # Reading a unit's settings evaluates all of them. If one fails, such as an
  # address that the 0.2.2 option types refuse, this notice stays quiet, so the
  # notice for that error is shown.
  renamed = service: units: let
    serviceConfig = config.systemd.services.${service}.serviceConfig;
    result = builtins.tryEval (units != [] && serviceConfig ? BPFProgram
      && !(nbLib.listenerSettings serviceConfig ? BPFProgram));
  in result.success && result.value;
  ports = lib.optional (renamed "tor" config.nix-bitcoin.torSocksUnits) "Tor's SOCKS port"
    ++ lib.optional (renamed "i2pd" config.nix-bitcoin.i2pdSamUnits) "i2pd's SAM port";
in {
  condition = ports != [];
  message = ''
    The socket units that hold ${lib.concatStringsSep " and " ports} no longer copy a
    `BPFProgram` without `ingress` or `egress` entries, so they get new unit names.
    A `nixos-rebuild switch` to this version replaces them and frees the
    ${if lib.length ports > 1 then "ports" else "port"} for a moment. Deploy with
    `nixos-rebuild boot` and reboot.
  '';
}
