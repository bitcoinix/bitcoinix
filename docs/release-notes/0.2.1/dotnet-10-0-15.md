#### .NET 10.0.15 for BTCPay Server and NBXplorer

The nixpkgs update moves BTCPay Server and NBXplorer to the .NET 10.0.15
runtime, a [security release](https://github.com/dotnet/core/blob/main/release-notes/10.0/10.0.15/10.0.15.md)
that fixes several ASP.NET Core denial of service, elevation of privilege and
information disclosure vulnerabilities. NBXplorer is updated from 2.6.17 to
2.6.23, which fixes Postgres startup retries and an indexer that could hang
after an error.
