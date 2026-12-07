{ pkgs, ... }:
{
  imports = [ ./lib/shellcheck-services.nix ];
  system.stateVersion = "26.05";
  test.shellcheckServices.sourcePrefix = toString ./shellcheck-services-missing-command.nix;
  systemd.services.example.serviceConfig = {
    ExecStart = pkgs.writeShellScript "valid-start" "echo ready";
    ExecStartPost = "${pkgs.coreutils}/bin/missing-post-start";
  };
}
