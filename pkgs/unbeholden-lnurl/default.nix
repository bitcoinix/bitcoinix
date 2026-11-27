{ lib
, buildGo126Module
, fetchFromGitHub
}:
buildGo126Module rec {
  pname = "unbeholden-lnurl";
  version = "0.7.0";

  src = fetchFromGitHub {
    owner = "unbeholdendev";
    repo = "unbeholden-lnurl";
    tag = "v${version}";
    hash = "sha256-grEVN0Mq0UY2XhPJrvUnkjjpkCmg0q+8KtbpleO4iPM=";
  };

  vendorHash = "sha256-KpeTQidAXnCdpaMCRTIk5TubovDGqRhhtcW/RjBJr1Q=";

  subPackages = [ "cmd/unbeholden-lnurl" ];
  ldflags = [ "-s" "-w" "-X main.version=v${version}" ];

  checkPhase = ''
    runHook preCheck
    go test ./cmd/... ./internal/...
    runHook postCheck
  '';

  meta = with lib; {
    description = "Self-hosted Lightning Address server for LND and Core Lightning";
    homepage = "https://github.com/unbeholdendev/unbeholden-lnurl";
    license = licenses.mit;
    mainProgram = "unbeholden-lnurl";
  };
}
