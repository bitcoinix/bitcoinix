{ config, options, lib, ... }:

with lib;
let
  inherit (config) services;
  nbLib = config.nix-bitcoin.lib;
  cln = services.clightning;
  # Throws for a `socksListenAddress` without a usable TCP port, which
  # ip-option-types.nix reports
  problem = builtins.tryEval nbLib.torClientProblem;
  # Whether only the option's default, which bitcoind, Core Lightning and lnd derive
  # from Tor's SOCKS port with `tor.proxy`, defines it
  usesDefault = option: option.highestPrio == (mkOptionDefault null).priority;
  # Core Lightning's plugins use Tor's SOCKS port unless Core Lightning has a proxy
  clnProxyUnset = usesDefault options.services.clightning.proxy
    || (let proxy = builtins.tryEval cln.proxy; in proxy.success && proxy.value == null);
  # Whether a setting that has no option of its own, such as an environment
  # variable, fails to evaluate. An override with `mkForce` of an attribute set
  # that holds it can replace the value that bitcoinix derives from Tor's SOCKS
  # port. An override of a string itself can't, because the module system
  # evaluates each definition, including the derived string, to find `mkForce`.
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  # unbeholden-lnurl sets it with `mkDefault` and `tor.proxy`. Without
  # `valueMeta` (older nixpkgs), assume that this definition applies.
  lnurlProxyPrio = options.services.unbeholden-lnurl.settings.valueMeta.configuration.options.outbound_proxy.highestPrio
    or (mkDefault null).priority;
  # The enabled settings that bitcoinix derives from Tor's SOCKS port. Each fails
  # evaluation while `torClientProblem` isn't null.
  users =
    optional (services.bitcoind.enable && services.bitcoind.tor.proxy
      && usesDefault options.services.bitcoind.proxy) "services.bitcoind.proxy"
    ++ optional (cln.enable && cln.tor.proxy && usesDefault options.services.clightning.proxy)
      "services.clightning.proxy"
    ++ optional (cln.enable && cln.plugins.clboss.enable && cln.tor.proxy && clnProxyUnset)
      "services.clightning.plugins.clboss.torify"
    ++ optional (cln.enable && cln.plugins.trustedcoin.enable && cln.plugins.trustedcoin.tor.proxy
      && clnProxyUnset && fails (config.systemd.services.clightning.environment.HTTPS_PROXY or null))
      "systemd.services.clightning.environment.HTTPS_PROXY"
    ++ optional (services.lnd.enable && services.lnd.tor.proxy
      && usesDefault options.services.lnd.tor-socks) "services.lnd.tor-socks"
    ++ optional (services.mempool.enable && services.mempool.tor.proxy
      && fails (services.mempool.settings.SOCKS5PROXY or null)) "services.mempool.settings.SOCKS5PROXY"
    ++ optional (services.orchard.enable && services.orchard.tor.proxy
      && fails (config.systemd.services.orchard.environment.TOR_PROXY_SERVER or null))
      "systemd.services.orchard.environment.TOR_PROXY_SERVER"
    ++ optional (services.unbeholden-lnurl.enable && services.unbeholden-lnurl.tor.proxy
      && lnurlProxyPrio == (mkDefault null).priority) "services.unbeholden-lnurl.settings.outbound_proxy"
    # barkd has no proxy option. With `tor.proxy`, its config file and environment
    # use Tor's SOCKS port.
    ++ optional (services.barkd.enable && services.barkd.tor.proxy) "barkd's `socks5_proxy` and `ALL_PROXY`"
    # Without the Tor client, btcpayserver-socks-endpoint.nix applies
    ++ optional (services.btcpayserver.enable && nbLib.torClientEnabled)
      "BTCPay Server's `socksendpoint`";
in {
  # ip-option-types.nix skips these settings, whose values fail for this reason
  inherit users;
  condition = problem.success && problem.value != null && users != [];
  message = ''
    These settings use Tor's SOCKS port (`services.tor.client.socksListenAddress`):
    ${concatStringsSep ", " users}.
    Before 0.2.2, bitcoinix used that address without checking that Tor listens there.
    Without the Tor client, this only worked with a SOCKS proxy outside `services.tor` at
    that address. Now these settings fail evaluation, because ${problem.value.reason or ""}
    ${problem.value.fix or ""}
  '';
}
