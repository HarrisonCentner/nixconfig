{ mkOpSecret, ... }:
{
  flake.modules.nixos.nix-cache-client =
    { config, lib, ... }:
    {
      services.onepassword-secrets.secrets.nixCacheNetrc = mkOpSecret {
        service = "nix-cache-${config.networking.hostName}";
        field = "netrc";
        owner = "root";
        services = [ ];
      };

      nix.settings = {
        substituters = [ "https://cache.hcentner.dev" ];
        trusted-public-keys = [
          "cache.hcentner.dev-1:p5au3i4f7HmB1sA5quSOfEDFNv0z17a8+Km+ZuHeRpI="
        ];
        fallback = true;
        netrc-file = lib.mkDefault config.services.onepassword-secrets.secretPaths.nixCacheNetrc;
      };
    };
}
