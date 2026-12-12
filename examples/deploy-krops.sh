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
nix-build --out-link "$tmpDir/krops-deploy" - <<'EOF'
let
  krops = (import <nix-bitcoin> {}).krops;

  extraSources = {
    # Skip uploading nixpkgs to the target node.
    # This works because /nix/store is shared with the target VM.
    nixpkgs.symlink = toString <nixpkgs>;

    nixos-config.file = toString <krops-vm-configuration.nix>;

    qemu-vm.file = toString <qemu-vm>;
  };
in
krops.pkgs.krops.writeCommand "krops-deploy" {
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
}
EOF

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

secretsPermissions() { c 'stat -c "%n %U %G %a" /var/src/secrets/*'; }
permissions=$(secretsPermissions)

# Other users must not be able to take populate's lock, which would block
# deployments, or read its run records.
checkPopulateStateIsPrivate() {
    # shellcheck disable=SC2016 # expands in the VM
    if ! c '[[ $(stat -c %a /var/src/.populate) == 700 ]] && ! runuser -u nobody -- test -x /var/src/.populate'; then
        >&2 echo "error: other users can access /var/src/.populate:"
        >&2 c 'ls -ld /var/src/.populate'
        exit 1
    fi
}
checkPopulateStateIsPrivate

echo
echo "Check that a lock taken before /var/src/.populate became private doesn't block deployments"
# Like on the first deployment with krops 2, before activation restricted the directory
c 'chmod 755 /var/src/.populate && install -m 644 /dev/null /var/src/.populate/lock'
# shellcheck disable=SC2016 # expands in the VM
c 'systemd-run --quiet --uid=nobody --unit=populate-lock-holder \
     "$(command -v flock)" -s /var/src/.populate/lock "$(command -v sleep)" infinity'
# flock exits with 75 if the lock is taken
c 'for _ in {1..50}; do
     flock -n -E 75 /var/src/.populate/lock true || { [[ $? == 75 ]] && exit; }
     sleep 0.1
   done
   >&2 echo "error: populate-lock-holder did not take the lock"
   exit 1'
c '/run/current-system/bin/switch-to-configuration test'
# The holder keeps the lock it took, but the deployment uses a new one
c 'systemctl is-active --quiet populate-lock-holder'
if ! c 'flock -n /var/src/.populate/lock true'; then
    >&2 echo "error: the lock of another user blocks deployments"
    exit 1
fi
checkPopulateStateIsPrivate

echo
echo "Deploy again, updating the existing node"
# Use a TMPDIR whose ssh control socket path would exceed the 104-108 bytes of
# a Unix socket path, like the default TMPDIR on macOS or in nested nix-shells.
# populate must then put its socket elsewhere.
longTmpDir=$tmpDir/$(printf '%0100d' 0)
mkdir "$longTmpDir"
TMPDIR=$longTmpDir "$tmpDir/krops-deploy"

# krops resets the permissions of the secrets it copies.
# setup-secrets must have set them up again.
if [[ $(secretsPermissions) != "$permissions" ]]; then
    >&2 echo "error: the secrets permissions changed after redeploying:"
    >&2 diff <(echo "$permissions") <(secretsPermissions) || :
    exit 1
fi
checkPopulateStateIsPrivate

echo
echo "Check that populate refuses a TMPDIR with a space"
# rsync would split the path of populate's ssh script below TMPDIR and run
# $tmpDir/a instead. The path is too long for the ssh control socket, so ssh,
# which refuses a socket path with a space, doesn't fail first.
cat > "$tmpDir/a" <<'EOF'
#!/bin/sh
touch "$0-ran"
exit 1
EOF
chmod +x "$tmpDir/a"
spaceTmpDir="$tmpDir/a b$(printf '%0100d' 0)"
mkdir "$spaceTmpDir"
if TMPDIR=$spaceTmpDir "$tmpDir/krops-deploy" 2>"$tmpDir/stderr"; then
    >&2 echo "error: krops deployed with a TMPDIR with a space"
    exit 1
fi
if [[ -e $tmpDir/a-ran ]] || ! grep -q "^error: populate can't run with whitespace" "$tmpDir/stderr"; then
    >&2 echo "error: populate didn't refuse a TMPDIR with a space:"
    >&2 cat "$tmpDir/stderr"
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
