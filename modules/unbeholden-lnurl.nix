{ config, lib, pkgs, ... }:

with lib;
let
  options.services.unbeholden-lnurl = {
    enable = mkEnableOption "Unbeholden LNURL, a Lightning Address server";
    backend = mkOption {
      type = types.enum [ "lnd" "clightning" ];
      default = "lnd";
      description = "The local Lightning node that creates invoices and pays vouchers.";
    };
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "HTTP server address.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 8081;
      description = "HTTP server port.";
    };
    dataDir = mkOption {
      type = types.path;
      # A path literal in a string would copy the data dir into the Nix store
      apply = toString;
      default = "/var/lib/unbeholden-lnurl";
      description = "The data directory, holding settlement cursors, voucher claims and zap receipts.";
    };
    user = mkOption {
      type = types.str;
      default = "unbeholden-lnurl";
      description = "The user as which to run Unbeholden LNURL.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      defaultText = "config.services.unbeholden-lnurl.user";
      description = "The group as which to run Unbeholden LNURL.";
    };
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.unbeholden-lnurl;
      defaultText = "config.nix-bitcoin.pkgs.unbeholden-lnurl";
      description = "The package providing Unbeholden LNURL.";
    };
    settings = mkOption {
      type = types.submodule (settings: {
        freeformType = yaml.type;
        options = {
          trusted_proxies = mkOption {
            type = with nbLib.types; listOf ipAddressOrRange;
            default = [];
            description = "IP addresses or CIDRs of reverse proxies whose `X-Forwarded-*` headers are trusted.";
          };
          outbound_proxy = mkOption {
            type = types.nullOr (nbLib.mkAddressType "lnurlSocks5Proxy" {
              description = "SOCKS5 URL with optional credentials and a numeric IP address and port, like socks5://user:password@127.0.0.1:9050 or socks5://[::1]:9050";
              check = url: isString url && hasPrefix "socks5://" url && (let
                parts = splitString "@" (removePrefix "socks5://" url);
              # Credentials keep SOCKS authentication and Tor stream isolation
              in length parts <= 2
                && (length parts == 1 || builtins.match nbLib.urlUserinfo (head parts) != null)
                && nbLib.types.ipAddressWithPort.check (last parts));
            });
            default = null;
            description = ''
              SOCKS5 proxy for notifications, webhooks, Nostr publishing and Lightning
              Address lookups. Credentials in the URL are world-readable in the Nix
              store. With Tor, they only isolate streams. Don't put a password here
              that a proxy checks. Percent-encode reserved characters in credentials.
            '';
          };
          verify_key_file = mkOption {
            type = types.str;
            default = "${secretsDir}/unbeholden-lnurl-verify";
            defaultText = "\${config.nix-bitcoin.secretsDir}/unbeholden-lnurl-verify";
            description = "File with the key for verify URLs. Changing it invalidates old verify URLs.";
          };
          withdraw_secret_file = mkOption {
            type = with types; nullOr str;
            default = if settings.config ? withdraw_secret then null
              else "${secretsDir}/unbeholden-lnurl-withdraw";
            defaultText = "\${config.nix-bitcoin.secretsDir}/unbeholden-lnurl-withdraw, or null if `withdraw_secret` is set";
            description = "File with the voucher secret. Changing it changes every voucher URL.";
          };
          addresses = mkOption {
            type = types.attrsOf (types.submodule {
              freeformType = yaml.type;
              options = {
                min_sendable = mkOption {
                  type = types.ints.positive;
                  description = "Minimum amount in millisatoshis.";
                };
                max_sendable = mkOption {
                  type = types.ints.positive;
                  description = "Maximum amount in millisatoshis.";
                };
              };
            });
            default = {};
            description = "Lightning Addresses by user name, or `*` for any name.";
          };
          withdraw = mkOption {
            type = with types; listOf (attrsOf yaml.type);
            default = [];
            description = "Withdrawal vouchers.";
          };
          notifications.ntfy = mkOption {
            type = with types; nullOr (attrsOf yaml.type);
            default = null;
            description = ''
              ntfy settlement notifications. For a token, set `token_file` to the path
              of a runtime file, as a string. The module rejects `token` and a Nix path,
              which would put the token in the Nix store. The URL and topic are
              world-readable in the store, and the module rejects credentials in the URL
              and a query (`?`) in either one.
            '';
          };
          notifications.webhooks = mkOption {
            type = with types; attrsOf (attrsOf yaml.type);
            default = {};
            description = ''
              Signed webhook endpoints by name. Each endpoint sets `secret_file` to the
              path of a runtime file, as a string. `secret` would put the signing key in
              the Nix store.
            '';
          };
          payments.clients = mkOption {
            type = types.attrsOf (types.submodule {
              freeformType = types.attrsOf yaml.type;
              options.allowed_ips = mkOption {
                type = types.listOf nbLib.types.ipAddressOrRange;
                default = [];
                description = "Numeric IP addresses or CIDR ranges allowed to use this payments client.";
              };
            });
            default = {};
            description = ''
              Payments API clients by name. Each client can pay from the node's Lightning
              balance. Each client sets `token_file` to the path of a runtime file, as a
              string. `token` would put the token in the Nix store.
            '';
          };
          nostr = mkOption {
            type = types.nullOr (types.submodule {
              freeformType = yaml.type;
              options.private_key_file = mkOption {
                type = types.str;
                default = "${secretsDir}/unbeholden-lnurl-nostr";
                defaultText = "\${config.nix-bitcoin.secretsDir}/unbeholden-lnurl-nostr";
                description = "File with the Nostr private key.";
              };
            });
            default = null;
            description = "Nostr zap receipts. Set to `{}` to enable them.";
          };
        };
      });
      default = {};
      description = ''
        Unbeholden LNURL configuration. See the
        [example config](https://github.com/unbeholdendev/unbeholden-lnurl/blob/main/config.example.yaml).
        `listen`, `state_dir` and the node connection are set by this module.
        The config is world-readable in the Nix store: put secrets in files.
      '';
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.unbeholden-lnurl;
  nbLib = config.nix-bitcoin.lib;
  torSocksUnits = nbLib.torSocksUnitsFor cfg.settings.outbound_proxy;
  secretsDir = config.nix-bitcoin.secretsDir;
  lnd = config.services.lnd;
  cln = config.services.clightning;
  clnrest = cln.plugins.clnrest;
  yaml = pkgs.formats.yaml {};

  isLnd = cfg.backend == "lnd";
  receiving = cfg.settings.addresses != {};
  withdraw = cfg.settings.withdraw != [];
  paymentsClients = cfg.settings.payments.clients != {};
  paying = withdraw || paymentsClients;
  ntfy = cfg.settings.notifications.ntfy != null;
  nostr = cfg.settings.nostr != null;
  webhooks = attrValues cfg.settings.notifications.webhooks;
  subscribing = ntfy || nostr
    || any (hook: elem "payment.received" (hook.events or [])) webhooks;
  # A path value, or a string with store context, copies the secret to the store.
  # A string can lead into the store, or through `environment.etc`, which can keep
  # the secret there, see `storeOrEtcPath` in ../pkgs/lib.nix.
  isRuntimePath = value: isString value && !hasContext value
    && !nbLib.storeOrEtcPath (absolute value);
  # The path that the service opens, before and after the kernel resolves it as
  # `resolvePath` in ../pkgs/lib.nix describes. The service starts a relative
  # path at its working dir.
  absolute = file: if hasPrefix "/" file then file else "${toString cfg.dataDir}/${file}";
  normalize = file:
    if isString file && !hasContext file then nbLib.resolvePath (absolute file) else file;
  # The key files by setting, with the secret that the module generates for each
  keyFiles = {
    verify_key_file = { secret = "unbeholden-lnurl-verify"; file = cfg.settings.verify_key_file; };
    withdraw_secret_file = { secret = "unbeholden-lnurl-withdraw"; file = cfg.settings.withdraw_secret_file; };
    "nostr.private_key_file" = { secret = "unbeholden-lnurl-nostr"; file = cfg.settings.nostr.private_key_file or null; };
  };
  ntfyConfig = cfg.settings.notifications.ntfy;
  # The service treats an empty value as unset, and `removeNulls` drops null
  isSet = value: value != null && value != "";
  # As Go's url.Parse, which the service's HTTP client uses. After an optional
  # scheme, `//` starts the authority, which ends at the first `/`, `?` or `#`.
  # An `@` in it ends the userinfo. Go rejects some userinfo, but it's in the
  # store all the same, so this counts it too.
  hasUserinfo = url: isString url
    && builtins.match "([a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/?#]*@.*" url != null;
  # The service posts to `<url>/<topic>` without escaping, so a `?` in either one
  # starts the query, where ntfy also accepts credentials (`auth`)
  hasQuery = value: isString value && hasInfix "?" value;
  storedSecrets =
    mapAttrsToList (name: _: "payments.clients.${name}.token_file")
      (filterAttrs (_: client: client ? token || !isRuntimePath (client.token_file or null))
        cfg.settings.payments.clients)
    ++ mapAttrsToList (name: _: "notifications.webhooks.${name}.secret_file")
      (filterAttrs (_: hook: hook ? secret || !isRuntimePath (hook.secret_file or null))
        cfg.settings.notifications.webhooks)
    # Unlike a payments client, ntfy works without a token
    ++ optional (ntfy && (isSet (ntfyConfig.token or null)
      || isSet (ntfyConfig.token_file or null) && !isRuntimePath ntfyConfig.token_file))
      "notifications.ntfy.token_file"
    ++ attrNames (filterAttrs (_: key: key.file != null && !isRuntimePath key.file) keyFiles);
  voucherIds = concatMap (voucher:
    if voucher.id or "" != "" then [ voucher.id ]
    else if voucher.prefix or "" != "" then
      genList (i: let n = toString (i + 1); in
        "${voucher.prefix}-${fixedWidthString (max 3 (stringLength n)) "0" n}")
        (voucher.count or 0)
    else []) cfg.settings.withdraw;
  duplicateVoucherIds = attrNames (filterAttrs (_: n: n > 1)
    (zipAttrsWith (_: length) (map (id: { ${id} = id; }) voucherIds)));
  # Declare a key as a secret only while its setting points at the default
  # file. With another file, nothing reads the secret, and without secret
  # generation, setup-secrets would fail on the missing default file.
  generatedSecrets = mapAttrsToList (_: key: key.secret) (filterAttrs (_: key:
    normalize key.file == normalize "${secretsDir}/${key.secret}") keyFiles);

  netnsIsolation = config.nix-bitcoin.netns-isolation;
  onion = config.nix-bitcoin.onionServices.unbeholden-lnurl.enable;

  # Match Go netip: a bare IPv4-mapped address is unmapped, but an explicit
  # IPv6 prefix keeps its family, even when it contains a dotted IPv4 tail.
  prefix = text: let
    parts = splitString "/" text;
    bits = nbLib.ipAddressBits (head parts);
    mapped = hasPrefix (substring 0 96 (nbLib.ipAddressBits "::ffff:0.0.0.0")) bits;
    bare = length parts == 1;
    address = if bare && mapped then substring 96 32 bits else bits;
  in {
    width = stringLength address;
    network = if bare then address else substring 0 (toInt (last parts)) address;
  };

  target = nbLib.address cfg.address;
  targetIP = prefix target;
  # On 127/8 Tor may connect from the assigned target itself or 127.0.0.1.
  torSources = if netnsIsolation.enable then [ netnsIsolation.bridgeIp ]
    else if targetIP.network == nbLib.ipAddressBits "0.0.0.0" then [ "127.0.0.1" ]
    else if targetIP.width == 32 && hasPrefix (prefix "127.0.0.0/8").network targetIP.network
      then unique [ target "127.0.0.1" ]
    else [ target ];
  sourceIPs = map prefix torSources;
  admitsTor = filter (text: let range = prefix text; in
    any (ip: range.width == ip.width && hasPrefix range.network ip.network) sourceIPs);
  exposedToOnion = paymentsClients && onion;
  unrestrictedClients = attrNames (filterAttrs (_: client: client.allowed_ips == [])
    cfg.settings.payments.clients);
  torTrustedProxies = optionals exposedToOnion (admitsTor cfg.settings.trusted_proxies);
  torAllowedClients = optionalAttrs exposedToOnion (filterAttrs (_: entries: entries != [])
    (mapAttrs (_: client: admitsTor client.allowed_ips)
      cfg.settings.payments.clients));

  runeFile = "${cfg.dataDir}/cln-rune";
  runuser = "${pkgs.util-linux}/bin/runuser";
  listVouchers = pkgs.writers.writeBashBin "unbeholden-lnurl-vouchers" ''
    # A relative key file starts at the data dir, as for the service
    cd ${escapeShellArg cfg.dataDir} || exit
    exec ${nbLib.runAsUserIfRoot cfg.user} \
      ${getExe cfg.package} -config ${configFile} -list-vouchers
  '';
  removeNulls = value:
    if isAttrs value then mapAttrs (_: removeNulls) (filterAttrs (_: v: v != null) value)
    else if isList value then map removeNulls value
    else value;
  listen = nbLib.bindAddressWithPort cfg.address cfg.port;
  configFile = yaml.generate "unbeholden-lnurl.yaml" (removeNulls cfg.settings // {
    inherit listen;
    state_dir = cfg.dataDir;
  } // (if isLnd then {
    lnd = {
      host = lnd.rpcEndpoint;
      tls_cert = lnd.certPath;
      macaroon = "/run/lnd/unbeholden-lnurl.macaroon";
    };
  } else {
    cln = {
      url = "https://${nbLib.addressWithPort clnrest.address clnrest.port}";
      rune_file = runeFile;
      ca_cert = "/run/unbeholden-lnurl/ca.pem";
    };
  }));

  lndMethods = optional receiving "/lnrpc.Lightning/AddInvoice"
    ++ optionals (receiving || subscribing) [
      "/lnrpc.Lightning/LookupInvoice"
      "/lnrpc.Lightning/ListInvoices"
      "/lnrpc.Lightning/SubscribeInvoices"
    ]
    ++ optionals paying [
      "/routerrpc.Router/SendPaymentV2"
      "/routerrpc.Router/TrackPaymentV2"
      "/lnrpc.Lightning/GetInfo"
    ];
  clnMethods = optional receiving "invoice"
    ++ optional (receiving || subscribing) "listinvoices"
    ++ optional subscribing "waitanyinvoice"
    ++ optionals paying [ "pay" "listpays" "getinfo" ];
  runeRestrictions = builtins.toJSON [ (map (method: "method=${method}") clnMethods) ];

  # clightning has no IDs of our own for runes. So it records the rune it
  # created for this service in its data dir, where the service can't write,
  # and revokes that rune when the service no longer uses it. It records the
  # rune, not its ID, because on a new or restored database the ID can belong
  # to another rune.
  recordedRuneFile = "${cln.dataDir}/unbeholden-lnurl-rune";
  recordedRuneId = pkgs.writeText "unbeholden-lnurl-rune-id.jq" ''
    .runes[] | select(.rune == $ENV.recorded and (.blacklisted | not)) | .unique_id
  '';
  revokeRecordedRune = ''
    if [[ -e ${recordedRuneFile} ]]; then
      cli=${cln.cli}/bin/lightning-cli
      id=$($cli showrunes | recorded=$(<${recordedRuneFile}) ${pkgs.jq}/bin/jq -r -f ${recordedRuneId})
      if [[ $id =~ ^[0-9]+$ ]]; then
        $cli blacklistrune "$id" "$id" > /dev/null
      fi
      rm ${recordedRuneFile}
    fi
  '';

  # Keep the recorded rune while the service has it and its restrictions match.
  # Otherwise revoke it, so that no rune with old permissions remains valid.
  runeAction = pkgs.writeText "unbeholden-lnurl-rune-action.jq" ''
    [.runes[] | select(.rune == $ENV.recorded)][0] as $rune
    | if $rune == null or $rune.blacklisted then "create"
      elif $ENV.rune == $ENV.recorded and
        [$rune.restrictions[] | [.alternatives[] | .fieldname + .condition + .value]] == $want
      then "keep"
      else "revoke \($rune.unique_id)" end
  '';
  # `cfg.dataDir` is writable by the service user, and the clightning data dir
  # by the clightning user. So access them only as these users, never as root.
  # The service's rune file only gets compared, never passed to lightning-cli.
  setupCln = nbLib.rootScript "unbeholden-lnurl-setup-cln" ''
    asCln() {
      ${runuser} -u ${cln.user} -- "$@"
    }
    cli() {
      asCln ${cln.cli}/bin/lightning-cli "$@"
    }
    asUser() {
      ${runuser} -u ${cfg.user} -- "$@"
    }
    jq=${pkgs.jq}/bin/jq
    restrictions=${escapeShellArg runeRestrictions}
    umask 077

    action=create
    recorded=$(asCln cat ${recordedRuneFile} 2>/dev/null) || recorded=
    if [[ $recorded ]]; then
      rune=$(asUser head -c 4096 ${runeFile} 2>/dev/null) || rune=
      result=$(cli showrunes \
        | rune=$rune recorded=$recorded $jq -r --argjson want "$restrictions" -f ${runeAction})
      read -r action id <<< "$result"
    fi
    if [[ $action == revoke ]]; then
      cli blacklistrune "$id" "$id" > /dev/null
    fi
    if [[ $action != keep ]]; then
      rune=$(cli createrune restrictions="$restrictions" | $jq -er .rune)
      asCln tee ${recordedRuneFile}.tmp <<< "$rune" > /dev/null
      asCln mv -T ${recordedRuneFile}.tmp ${recordedRuneFile}
      tmp=$(asUser mktemp ${runeFile}.XXXXXX)
      asUser tee "$tmp" <<< "$rune" > /dev/null
      asUser mv -T "$tmp" ${runeFile}
    fi

    cert=$(cli listconfigs clnrest-certs | ${clnrest.serverCertPathFromConfigs})
    asCln cat "''${cert%/*}/ca.pem" | asUser tee /run/unbeholden-lnurl/ca.pem > /dev/null
  '';
in {
  inherit options;

  config = mkMerge [ (mkIf (cln.enable && !(cfg.enable && !isLnd)) {
    systemd.services.clightning.postStart = mkAfter revokeRecordedRune;
  }) (mkIf cfg.enable {
    assertions = [ {
      assertion = receiving || paying || ntfy || webhooks != [] || nostr;
      message = "services.unbeholden-lnurl requires addresses, withdraw vouchers, payments clients, notifications or nostr in its settings.";
    } {
      assertion = duplicateVoucherIds == [];
      message = "services.unbeholden-lnurl: duplicate withdraw voucher IDs: ${concatStringsSep ", " duplicateVoucherIds}";
    } {
      assertion = storedSecrets == [];
      message = ''
        services.unbeholden-lnurl: set ${concatStringsSep ", " storedSecrets} to the path
        of a new persistent file outside /etc, /run, the store and
        `nix-bitcoin.secretsDir`, as a string, instead of `token`, `secret`, a Nix path, a
        path through an `environment.etc` entry or a path in the store, also below a
        NixOS link like `/run/current-system`, and remove such an entry, unless it makes
        the secrets dir or a dir above it, which other services read too. A file that a
        secrets tool like agenix makes at each boot is fine. `token`, `secret`, a Nix path, a
        store path and an entry with a `text`, a Nix path or a store source put the
        secret in the world-readable Nix store, where every local user can read it. If
        the secret was there, make a new secret unless you trust every local user, and
        revoke the old token or secret where its server allows it. Otherwise put the
        same secret in that file.
      '';
    } {
      assertion = !isSet (cfg.settings.withdraw_secret or null);
      message = ''
        services.unbeholden-lnurl: remove `withdraw_secret`. A voucher secret there is
        in the world-readable Nix store, where every local user can read it. If you
        have vouchers, a local user can claim the unclaimed ones with the voucher
        secret and the voucher IDs from the config. bitcoinix generates the voucher
        secret in its default file, `unbeholden-lnurl-withdraw` in
        `nix-bitcoin.secretsDir`, if it generates your other secrets. At another
        `withdraw_secret_file`, put the secret there yourself. A new secret changes
        every voucher URL. Unless you trust every local user, use a new secret.
        Otherwise put the same secret in that file, or with krops or NixOps in your
        deployment's copy of it, before you deploy. See the 0.2.3 upgrade notes.
      '';
    } {
      assertion = !(withdraw && !isSet cfg.settings.withdraw_secret_file);
      message = ''
        services.unbeholden-lnurl: withdraw vouchers need a voucher secret in
        `withdraw_secret_file`. Remove `withdraw_secret` if you set it, also to null
        or `""`. Remove `withdraw_secret_file = null` or `""` too, if you set it.
        The service then reads the secret from the default file,
        `unbeholden-lnurl-withdraw` in `nix-bitcoin.secretsDir`. Or set
        `withdraw_secret_file` to the path of a runtime file, as a string.
      '';
    } {
      # Go's HTTP client sends the userinfo as basic auth, unless a token sets
      # the Authorization header
      assertion = !hasUserinfo (ntfyConfig.url or null);
      message = ''
        services.unbeholden-lnurl: remove the credentials from `notifications.ntfy.url`.
        The URL is in the world-readable Nix store, so every local user can read them.
        With an ntfy token, the service ignores them anyway. Unless you trust every
        local user, change the password at the ntfy server, or delete the token there
        if the URL holds one. Use an ntfy access token instead. Set `token_file` to
        the path of a runtime file with the token, as a string. See the 0.2.3 upgrade
        notes.
      '';
    } {
      assertion = !hasQuery (ntfyConfig.url or null) && !hasQuery (ntfyConfig.topic or null);
      message = ''
        services.unbeholden-lnurl: remove the `?` and the query after it from
        `notifications.ntfy.url` and `notifications.ntfy.topic`. ntfy accepts
        credentials in the query, and every local user can read both settings in the
        Nix store. The module rejects every query, also one with only ntfy options
        like `priority`. If the query held credentials, replace them unless you trust
        every local user, and set `token_file` to the path of a runtime file with an
        ntfy access token, as a string. See the 0.2.3 upgrade notes.
      '';
    } {
      assertion = torTrustedProxies == [];
      message = ''
        services.unbeholden-lnurl: `trusted_proxies` admits ${concatStringsSep " or " torSources}, where Tor connects from,
        through ${concatStringsSep ", " torTrustedProxies}.
        An onion client could then send `X-Forwarded-For` with an allowed address and pass the payments
        clients' `allowed_ips`. Remove these entries, or disable nix-bitcoin.onionServices.unbeholden-lnurl.
      '';
    } {
      assertion = torAllowedClients == {};
      message = ''
        services.unbeholden-lnurl: the `allowed_ips` of payments clients ${concatStringsSep ", " (attrNames torAllowedClients)}
        admit ${concatStringsSep " or " torSources}, where Tor connects from, through ${concatStringsSep ", " (unique (concatLists (attrValues torAllowedClients)))}.
        Onion clients pass these allowlists. Remove these entries, or disable nix-bitcoin.onionServices.unbeholden-lnurl.
      '';
    } ];

    warnings = optional (paymentsClients && !netnsIsolation.enable) ''
      services.unbeholden-lnurl: payments clients without nix-bitcoin.netns-isolation.
      While the service is down or connecting to its node, another local user can listen
      on ${listen}, receive the clients' tokens and pay from the node.
      Enable nix-bitcoin.netns-isolation.
    '' ++ optional (exposedToOnion && unrestrictedClients != []) ''
      services.unbeholden-lnurl: the onion service exposes the payments API at /payments.
      Anyone with the onion address and a token of ${concatStringsSep ", " unrestrictedClients} can pay,
      since these clients have no `allowed_ips`. Set `allowed_ips`, or disable
      nix-bitcoin.onionServices.unbeholden-lnurl.
    '';

    services.lnd = mkIf isLnd {
      enable = true;
      macaroons.unbeholden-lnurl = {
        inherit (cfg) user;
        permissions = concatMapStringsSep ","
          (method: builtins.toJSON { entity = "uri"; action = method; }) lndMethods;
      };
    };
    services.clightning = mkIf (!isLnd) {
      enable = true;
      plugins.clnrest.enable = true;
    };

    services.unbeholden-lnurl.settings.outbound_proxy = mkIf cfg.tor.proxy
      (mkDefault "socks5://${config.nix-bitcoin.torClientAddressWithPort}");

    environment.systemPackages = optional withdraw listVouchers;

    systemd.tmpfiles.rules = [
      "d '${cfg.dataDir}' 0700 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.unbeholden-lnurl = {
      wantedBy = [ "multi-user.target" ];
      # `requires` stops this with the backend, but doesn't start it again when
      # the backend comes back. The backend starts it, see below.
      requires = [ "${cfg.backend}.service" ];
      # Connect to the Tor SOCKS port only while systemd holds it
      bindsTo = torSocksUnits;
      # So that a switch runs setup-secrets before this (not `requires`, see ./bitcoind.nix)
      wants = [ "nix-bitcoin-secrets.target" ];
      after = [ "${cfg.backend}.service" "nix-bitcoin-secrets.target" ] ++ torSocksUnits;
      # A public Go listener, like lnd's ports. See ./lnd.nix
      environment.GODEBUG = "multipathtcp=0";
      serviceConfig = nbLib.defaultHardening // {
        ExecStartPre = optional (!isLnd) setupCln;
        ExecStart = "${getExe cfg.package} -config ${configFile}";
        User = cfg.user;
        Group = cfg.group;
        RuntimeDirectory = "unbeholden-lnurl";
        RuntimeDirectoryMode = "0700";
        WorkingDirectory = cfg.dataDir;
        ReadWritePaths = [ cfg.dataDir ];
        Restart = "on-failure";
        RestartSec = "10s";
        # The server waits up to 2m10s for open requests when stopping
        TimeoutStopSec = "150s";
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
    };

    # Like `startRtl` in ./rtl.nix: `wantedBy` on the backend would make lnd,
    # which sends STOPPING=1 as it shuts down, restart at once.
    systemd.services.${cfg.backend}.serviceConfig.ExecStartPost = [
      "-+${config.systemd.package}/bin/systemctl start --no-block unbeholden-lnurl.service"
    ];

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
    };
    users.groups.${cfg.group} = {};

    nix-bitcoin.secrets = genAttrs generatedSecrets (_: { inherit (cfg) user; });
    nix-bitcoin.generateSecretsCmds.unbeholden-lnurl = concatMapStrings (name: ''
      if isAbsent ${name}; then
        writeSecret ${name} ${pkgs.openssl}/bin/openssl rand -hex 32
      else
        checkKey ${name} "LNURL identities and voucher URLs"
      fi
    '') generatedSecrets;
  }) ];
}
