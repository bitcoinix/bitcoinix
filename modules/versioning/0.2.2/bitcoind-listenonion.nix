{ config, lib, ... }:

with lib;
let
  cfg = config.services.bitcoind;

  # The settings below as bitcoind reads them from `bitcoin.conf`. On networks
  # other than mainnet, the generated options and `extraConfig` start in the
  # network's section. Settings of another network's section don't apply.
  network = if cfg.network == "mainnet" then "main" else cfg.network;
  # Core's `InterpretBool`: empty or a number other than 0
  isTrue = value: value == "" || builtins.match "[+-]?0*[1-9].*" value != null;
  # The proxy throws while Tor doesn't listen on the SOCKS port it derives from
  # (see tor-proxy-needs-the-tor-client.nix) or for a value that the new option
  # type rejects (see ip-option-types.nix). Before 0.2.2, bitcoind used it as
  # set, which any value but "" and "0" stands for here.
  proxy = let value = builtins.tryEval cfg.proxy; in
    if value.success then value.value else "tor";
  generatedConfig = ''
    listen=${if cfg.listen || cfg.listenWhitelisted then "1" else "0"}
    ${optionalString (proxy != null) "proxy=${proxy}"}
    ${optionalString (cfg.i2p != false) "i2psam=i2pd"}
  '';
  # `<section>.<name>=<value>` options, in file order
  parsed = foldl' (state: line: let
      text = trim (head (splitString "#" line));
      header = builtins.match "\\[(.*)]" text;
      option = builtins.match "([^=]*)=(.*)" text;
      key = builtins.match "(([^.]*)[.])?(.*)" (state.prefix + trim (head option));
      name = elemAt key 2;
      value = trim (elemAt option 1);
      # `no<name>=<value>` negates the option, or sets it to 1 if `value` is false
      negation = hasPrefix "no" name;
    in
      if header != null then state // { prefix = "${head header}."; }
      else if option == null then state
      else state // {
        options = state.options ++ [ {
          section = toString (elemAt key 1);
          name = if negation then removePrefix "no" name else name;
          negated = negation && isTrue value;
          value = if negation then "1" else value;
        } ];
      }
    ) { prefix = optionalString (network != "main") "${network}."; options = []; }
    (splitString "\n" (generatedConfig + cfg.extraConfig));
  # The values in the network section, then in the default section
  sections = name: map (section: filter (option: option.section == section && option.name == name) parsed.options)
    [ network "" ];
  # A negation drops the values before it
  afterNegation = foldl' (values: option: if option.negated then [] else values ++ [ option.value ]) [];
  lastNegated = values: values != [] && (last values).negated;
  # Core's `GetArgs`: values of both sections, unless the network section ends with a negation
  getArgs = name: let s = sections name; in
    afterNegation (head s) ++ optionals (!lastNegated (head s)) (afterNegation (last s));
  # Core's `GetArg`: the first value of the network section, else of the default section
  getArg = name: let
    get = values: let remaining = afterNegation values; in
      if remaining != [] then head remaining
      else if lastNegated values then "0"
      else null;
    s = sections name;
  in if get (head s) != null then get (head s) else get (last s);
  getBool = name: default: let value = getArg name; in
    if value == null then default else isTrue value;

  # bitcoind before 0.2.2 used Tor's control port when it listened, unless
  # `listenonion=0`
  listenOnion = getBool "listen" true && getBool "listenonion" true;
  # Core reads the files of `includeconf` in the network section and in the
  # default section, each after its own last negation. Their settings are
  # unknown here. They can change any setting of bitcoin.conf, also `listen`
  # and `listenonion`, for example with `[main]` on mainnet or with a negation.
  includes = any (values: afterNegation values != []) (sections "includeconf");
  # The bitcoind-remote.nix preset runs no local bitcoind
  local = config.systemd.services.bitcoind.serviceConfig.Type == "notify";
  onlynet = map toLower (getArgs "onlynet");
  onionReachable = onlynet == [] || elem "onion" onlynet;
  # A proxy for all networks or `=onion` sets the onion proxy, `-onion` overrides it
  proxyForOnion = foldl' (set: proxy: let
      parts = builtins.match "(.*)=([^=]*)" proxy;
      net = if parts == null then "" else toLower (elemAt parts 1);
      address = if parts == null then proxy else head parts;
    in if net == "" || net == "onion" then !elem address [ "" "0" ] else set
  ) false (getArgs "proxy");
  onion = getArg "onion";
  onionProxy = if elem onion [ null "" ] then proxyForOnion else onion != "0";
  i2pReachable = !elem (getArg "i2psam") [ null "" ]
    && (onlynet == [] || elem "i2p" onlynet);
  # Without `torcontrol`, bitcoind reaches Tor's control port at its default
  # `127.0.0.1:9051`, but not from its own namespace with netns-isolation.
  # Tor listens on 127.0.0.1 for a port without an address.
  torControlPort = config.services.tor.enable && !config.nix-bitcoin.netns-isolation.enable
    && any (port:
      port == 9051 || builtins.isAttrs port && port.unix == null && port.port == 9051
        && elem port.addr [ null "127.0.0.1" "0.0.0.0" "localhost" ]
    ) (toList config.services.tor.settings.ControlPort);
in
{
  # `local` last: it evaluates the unit, which uses other options' values
  condition = cfg.enable && (includes || listenOnion && (
    getArg "listenonion" != null
    || getArg "torcontrol" != null
    || getArg "torpassword" != null
    || torControlPort
    # bitcoind expected to get Tor's SOCKS port from the control port. With
    # `onion=0`, `onlynet=onion` failed before.
    || !onionProxy && onion != "0" && onlynet != [] && onionReachable
    || !onionProxy && getBool "privatebroadcast" false && onionReachable && !i2pReachable
  )) && local;
  message = ''
    bitcoind now always runs with `-listenonion=0`, also when `extraConfig` sets
    `listenonion`. It no longer connects to a Tor control port, so it no longer
    creates and announces its own onion service or takes Tor's SOCKS port from
    there. Without a proxy for onion peers, bitcoind can't reach them. It doesn't
    start with `onlynet=onion`, or with `privatebroadcast=1` and without I2P.
    For an onion service that bitcoind announces, set
    `nix-bitcoin.onionServices.bitcoind.public = true`. It has a new onion address.
  '' + optionalString includes ''
    This notice can't check the files that `includeconf` in `extraConfig` loads.
    Check them for settings that let bitcoind use a Tor control port (`listen`,
    `listenonion`, `torcontrol`, `torpassword`), and for `onlynet=onion` or
    `privatebroadcast=1` without `proxy` or `onion`.
  '';
}
