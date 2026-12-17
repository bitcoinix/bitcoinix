#### Fixes

- With a public Core Lightning onion service, Core Lightning announced the port of the
  service's first mapping. When another mapping came first, peers dialed a port that
  didn't reach it. It now announces the port that forwards to its peer port, as lnd does.
- After a change of `services.lnd.certificate.extraIPs` or `extraDomains`, a switch made a
  new certificate, but lnd kept serving the old one until a manual restart. lnd now
  restarts after the new certificate is written. A wildcard domain like `*.example.com`
  no longer keeps an old certificate for a matching name like `a.example.com`.
- `lnd-create-macaroons` now decodes the macaroons it bakes as the lnd user instead of root.
- `onion-addresses`, and with it `nodeinfo`, failed for an onion service with a `secretKey`
  or another `path`, and with a relocated Tor `DataDirectory`. It now reads each hostname
  from the onion service's own dir.
- After deleting stale root keys, `lnd-restart-after-macaroon-cleanup` restarted lnd while its
  server was starting, which could make lnd panic and its unit fail. It now waits until lnd's
  server is active, for about a minute at most.
- A switch could start a service while setup-secrets was writing the secrets, so the
  service failed to read them. Services that read secrets now wait for setup-secrets.
- An evaluation with Fulcrum and electrs on the same port failed with a type error instead
  of the message about the port clash.
