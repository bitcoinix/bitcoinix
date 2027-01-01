#### krops keeps the modes of the secrets on the node

krops no longer resets the modes of the secrets on the node. Before, the sync gave the
secrets dir and the secrets their local modes. No service could then read its secrets during
the build, and a failed build left them closed until the next successful deployment. Now
unchanged secrets stay readable during the build and after a failed build. A changed secret
belongs to root and keeps its old mode, and a new one is readable by root only, until
setup-secrets runs at the end of the activation. This applies only to the file source
`secrets`, as in `examples/krops/sources.nix`. Other sources and other krops keep the old
behavior.
