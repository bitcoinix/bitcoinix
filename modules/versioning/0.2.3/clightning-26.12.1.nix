{ config, ... }:

{
  condition = config.services.clightning.enable;
  message = ''
    Core Lightning is updated to 26.12.1, which upgrades its database on the first
    start. Core Lightning 26.06 refuses to start with the upgraded database: before
    you roll back to a system generation with 26.06, downgrade the database with
    `lightning-downgrade`.
  '';
}
