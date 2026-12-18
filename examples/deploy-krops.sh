#!/usr/bin/env bash
set -euo pipefail

# This script demonstrates how to set up a bitcoinix node with krops.
# The node is deployed to a minimal NixOS QEMU VM.
# Running this script leaves no traces on your host system.

# This demo is a template for your own experiments.
# Run with option `--interactive` or `-i` to start a shell for interacting with
# the node.

# MAKE SURE TO REPLACE the SSH identity file if you use this script for
# anything serious.

if [[ ! -v NIX_BITCOIN_EXAMPLES_DIR ]]; then
    echo "Running script in nix shell env..."
    cd "${BASH_SOURCE[0]%/*}"
    exec nix-shell --run "./${BASH_SOURCE[0]##*/} $*"
else
    cd "$NIX_BITCOIN_EXAMPLES_DIR"
fi

source qemu-vm/run-vm.sh

echo "Building the target VM"
# Build the initial VM to which the bitcoinix node is deployed via krops
nix-build --out-link "$tmpDir/vm" - <<'EOF'
(import <nixpkgs/nixos> {
  configuration = { config, lib, ... }: {
    imports = [ <qemu-vm/vm-config.nix>  ];
    services.openssh.enable = true;

    # Silence the following warning that appears when deploying via krops:
    # warning: Nix search path entry '/nix/var/nix/profiles/per-user/root/channels' does not exist, ignoring
    nix.nixPath = lib.mkForce [];

    system.stateVersion = lib.mkDefault config.system.nixos.release;
  };
}).config.system.build.vm
EOF

sshPort=60734
# Start the VM in the background
runVM "$tmpDir/vm" "$sshPort"

# Build the krops deploy script
export sshPort
cat > "$tmpDir/krops-deploy.nix" <<'EOF'
let
  krops = (import <nix-bitcoin> {}).krops;

  extraSources = {
    # Skip uploading nixpkgs to the target node.
    # This works because /nix/store is shared with the target VM.
    nixpkgs.symlink = toString <nixpkgs>;

    nixos-config.file = toString <krops-vm-configuration.nix>;

    qemu-vm.file = toString <qemu-vm>;
  };

  deployArgs = {
    source = import <krops/sources.nix> { inherit extraSources krops; };
    force = true;
    target = {
      user = "root";
      host = "127.0.0.1";
      port = builtins.getEnv "sshPort";
      extraOptions = [
        "-i" (toString <qemu-vm/id-vm>) "-oConnectTimeout=1"
        "-oStrictHostKeyChecking=no" "-oUserKnownHostsFile=/dev/null" "-oLogLevel=ERROR"
      ];
    };

    # "test" instead of "switch" to avoid installing a bootloader which
    # is not possible in this VM
    command = targetPath: ''
      nixos-rebuild test -I /var/src
    '';
  };
in {
  deploy = krops.pkgs.krops.writeCommand "krops-deploy" deployArgs;

  # Syncs the sources without a rebuild, like a deployment whose build fails
  sync = krops.pkgs.krops.writeCommand "krops-sync" (deployArgs // { command = _: "true"; });
}
EOF
nix-build --out-link "$tmpDir/krops-deploy" -A deploy "$tmpDir/krops-deploy.nix"
nix-build --out-link "$tmpDir/krops-sync" -A sync "$tmpDir/krops-deploy.nix"

echo "Building the bitcoinix node"
# Pre-build the bitcoinix node outside of the VM to save some time
nix-build --out-link "$tmpDir/store-paths" -E '
let
  system = (import <nixpkgs/nixos> { configuration = <krops-vm-configuration.nix>; }).system;
  pkgs = import <nixpkgs> {};
in
  pkgs.closureInfo { rootPaths = [ system ]; }
' > /dev/null

vmWaitForSSH

# Add the store paths that include the bitcoinix node
# to the nix store db in the VM
c "nix-store --load-db < $(realpath "$tmpDir/store-paths")/registration"

echo
echo "Generate secrets"
nix-shell --run generate-secrets

echo
echo "Deploy with krops"
"$tmpDir/krops-deploy"

# The secrets dir is listed too, because its mode matters as well
secretsPermissions() { c 'stat -c "%n %U %G %a" /var/src/secrets /var/src/secrets/*'; }
permissions=$(secretsPermissions)
checkSecretsPermissions() {
    if [[ $(secretsPermissions) != "$permissions" ]]; then
        >&2 echo "error: the secrets permissions changed after $1:"
        >&2 diff <(echo "$permissions") <(secretsPermissions) || :
        exit 1
    fi
}

echo
echo "Deploy again, updating the existing node"
# Close the secrets on the node, so that only setup-secrets can open them again
c 'chmod 0700 /var/src/secrets && chown root:root /var/src/secrets/* && chmod 0600 /var/src/secrets/*'
"$tmpDir/krops-deploy"

# setup-secrets must have set them up again in the activation
checkSecretsPermissions "redeploying"

echo
echo "Sync again without a rebuild, like a deployment whose build fails"
"$tmpDir/krops-sync"

# krops keeps the modes on the node, so the secrets stay readable without a
# successful build
checkSecretsPermissions "a sync without a rebuild"

echo
echo "Sync a new, a changed, a touched and a deleted secret"
# A dotfile, which the glob of secretsPermissions doesn't list
testSecretPermissions() { c 'stat -c "%U %G %a" /var/src/secrets/.krops-test'; }
checkTestSecret() {
    if [[ $(testSecretPermissions) != "$1" ]]; then
        >&2 echo "error: /var/src/secrets/.krops-test is '$(testSecretPermissions)', expected '$1'"
        exit 1
    fi
}
# A failed run can leave the local file, which the deploys above then synced
c 'rm -f /var/src/secrets/.krops-test'
echo new > secrets/.krops-test
chmod 644 secrets/.krops-test
"$tmpDir/krops-sync"
# A new secret is readable by root only
checkTestSecret "root root 600"
# As if setup-secrets had handed it to a service
c 'chown bitcoin:bitcoin /var/src/secrets/.krops-test && chmod 440 /var/src/secrets/.krops-test'
echo changed > secrets/.krops-test
"$tmpDir/krops-sync"
# A changed secret keeps its mode, but its old owner loses it
checkTestSecret "root root 440"
c 'chown bitcoin:bitcoin /var/src/secrets/.krops-test'
touch -t 200001010000 secrets/.krops-test
"$tmpDir/krops-sync"
# A secret with the same content but a new mtime keeps its owner
checkTestSecret "bitcoin bitcoin 440"
rm secrets/.krops-test
"$tmpDir/krops-sync"
if ! c 'test ! -e /var/src/secrets/.krops-test'; then
    >&2 echo "error: /var/src/secrets/.krops-test is still on the node, or the check failed"
    exit 1
fi

echo
echo "Bitcoin Core service:"
c systemctl status bitcoind
echo
echo "Bitcoin Core network:"
c bitcoin-cli getnetworkinfo
echo
echo "lightning-cli state:"
c lightning-cli getinfo
echo
echo "Node info:"
c nodeinfo

case ${1:-} in
    -i|--interactive)
        . ./start-bash-session.sh
        ;;
esac

# Cleanup happens at exit (defined in qemu-vm/run-vm.sh)
