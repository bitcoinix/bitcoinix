{ config, lib, ... }:

with lib;
let
  cfg = config.services.unbeholden-lnurl;
  # `or` also gives null for a null `ntfy`
  url = cfg.settings.notifications.ntfy.url or null;
  topic = cfg.settings.notifications.ntfy.topic or null;
  # As in ../../unbeholden-lnurl.nix
  hasUserinfo = isString url
    && builtins.match "([a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/?#]*@.*" url != null;
  hasQuery = value: isString value && hasInfix "?" value;
in
{
  condition = cfg.enable && (hasUserinfo || hasQuery url || hasQuery topic);
  message = ''
    Unbeholden LNURL now rejects credentials in `notifications.ntfy.url`. It also
    rejects a `?` in the URL and in `notifications.ntfy.topic`, because ntfy accepts
    credentials in the query. Every local user can read them in the Nix store, and
    they stay there until garbage collection. With the password, a local user can
    log in to the ntfy server as that user. They can post to the user's topics, and
    read them if the user may. With an ntfy token, the service ignores a user name
    and password in the URL, but it still sends the query.
    If you only used the query for ntfy options like `priority`, just remove it.
    Otherwise, unless you trust every local user, change the password at the ntfy
    server, or delete the token there if the URL or topic holds one. Remove the
    credentials and the query from the URL and the topic. Use an ntfy access token
    instead. Copy it with
    `install -o ${cfg.user} -g ${cfg.group} -m 400 <token> <file>` to a file
    outside the store and `nix-bitcoin.secretsDir`, and set `token_file` to that
    path, as a string.
  '';
}
