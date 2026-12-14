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

# Build a krops script that runs the command $2 on the node after copying the sources
export sshPort
buildKropsCommand() {
kropsCommand=$2 nix-build --out-link "$tmpDir/$1" - <<'EOF'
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

  command = targetPath: builtins.getEnv "kropsCommand";
}
EOF
}
# "test" instead of "switch" to avoid installing a bootloader which
# is not possible in this VM
buildKropsCommand krops-deploy 'nixos-rebuild test -I /var/src'
# Like a deployment whose evaluation or build fails, so the node doesn't activate
buildKropsCommand krops-fail 'exit 1'
# Only copies the sources
buildKropsCommand krops-populate 'true'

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
echo "Check that activation restricts /var/src/.populate and keeps a lock held there"
# Like after a deployment with another populate, before activation restricted the directory
c 'chmod 755 /var/src/.populate && install -m 644 /dev/null /var/src/.populate/lock'
# Like a process that reads /var/src while it holds a shared lock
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
oldLock=$(c 'stat -c %i /var/src/.populate/lock')
c '/run/current-system/bin/switch-to-configuration test'
checkPopulateStateIsPrivate
# Deployments must still wait for the holder
# shellcheck disable=SC2016 # expands in the VM
if ! c '[[ $(stat -c %i /var/src/.populate/lock) == '"$oldLock"' ]] && ! flock -n /var/src/.populate/lock true'; then
    >&2 echo "error: activation released the lock of populate-lock-holder:"
    >&2 c 'ls -li /var/src/.populate/lock'
    exit 1
fi
c 'systemctl stop populate-lock-holder'

echo
echo "Check that populate creates /var/src/.populate private without activation"
# Like a first deployment with krops 2 that fails before activation
c 'rm -r /var/src/.populate'
if "$tmpDir/krops-fail"; then
    >&2 echo "error: krops-fail succeeded"
    exit 1
fi
checkPopulateStateIsPrivate

echo
echo "Check that populate replaces a lock taken while /var/src/.populate was public"
c 'chmod 755 /var/src/.populate && install -m 644 /dev/null /var/src/.populate/lock'
# shellcheck disable=SC2016 # expands in the VM
c 'systemd-run --quiet --uid=nobody --unit=populate-lock-holder-2 \
     "$(command -v flock)" -s /var/src/.populate/lock "$(command -v sleep)" infinity'
# flock exits with 75 if the lock is taken
c 'for _ in {1..50}; do
     flock -n -E 75 /var/src/.populate/lock true || { [[ $? == 75 ]] && exit; }
     sleep 0.1
   done
   >&2 echo "error: populate-lock-holder-2 did not take the lock"
   exit 1'
oldLock=$(c 'stat -c %i /var/src/.populate/lock')
# populate restricts /var/src/.populate, waits for the holder, and then
# replaces the lock, which the holder could take again otherwise
timeout 300 "$tmpDir/krops-populate" 2>"$tmpDir/stderr" &
populatePid=$!
for _ in {1..600}; do
    grep -q 'waiting for the lock' "$tmpDir/stderr" && break
    sleep 0.5
done
if ! grep -q 'waiting for the lock' "$tmpDir/stderr"; then
    >&2 echo "error: populate didn't wait for the lock of populate-lock-holder-2:"
    >&2 cat "$tmpDir/stderr"
    exit 1
fi
# populate restricted /var/src/.populate before it started waiting
checkPopulateStateIsPrivate
c 'systemctl stop populate-lock-holder-2'
if ! wait "$populatePid"; then
    >&2 echo "error: krops-populate failed:"
    >&2 cat "$tmpDir/stderr"
    exit 1
fi
# shellcheck disable=SC2016 # expands in the VM
if ! c '[[ $(stat -c %i /var/src/.populate/lock) != '"$oldLock"' && $(stat -c %a /var/src/.populate/lock) == 600 ]]'; then
    >&2 echo "error: populate didn't replace the lock:"
    >&2 c 'ls -li /var/src/.populate/lock'
    exit 1
fi
if c 'runuser -u nobody -- flock -n -s /var/src/.populate/lock true 2>/dev/null'; then
    >&2 echo "error: other users can take the lock"
    exit 1
fi
checkPopulateStateIsPrivate

echo
echo "Check that populate works with a TMPDIR with a space"
# Unpatched, ssh would split the path of its control socket below the short
# TMPDIR, and rsync the path of populate's ssh script below the long one, for
# which the socket would go elsewhere, and run $tmpDir/a instead.
cat > "$tmpDir/a" <<'EOF'
#!/bin/sh
touch "$0-ran"
exit 1
EOF
chmod +x "$tmpDir/a"
for spaceTmpDir in "$tmpDir/a b" "$tmpDir/a b$(printf '%0100d' 0)"; do
    mkdir "$spaceTmpDir"
    if ! TMPDIR=$spaceTmpDir "$tmpDir/krops-populate"; then
        >&2 echo "error: populate failed with TMPDIR=$spaceTmpDir"
        exit 1
    fi
    if [[ -e $tmpDir/a-ran ]]; then
        >&2 echo "error: populate ran a program another user could have created, with TMPDIR=$spaceTmpDir"
        exit 1
    fi
done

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
