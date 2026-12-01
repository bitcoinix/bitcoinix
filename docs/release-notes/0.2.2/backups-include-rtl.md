#### Backups include RTL's data dir

With RTL, `services.backups` now also backs up RTL's data dir. It holds
`RTL-Config.json` with the 2FA secret that you set up in RTL. Before, a restored RTL
had its password but no 2FA.
