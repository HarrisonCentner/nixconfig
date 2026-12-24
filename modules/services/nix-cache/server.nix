{ inputs, mkOpSecret, ... }:
let
  tunnelId = "9ba87e50-242e-43b7-816b-1f357c0a36d2";
  mkNiks3Secret =
    field:
    mkOpSecret {
      service = "niks3";
      inherit field;
      services = [ "niks3" ];
    };
in
{
  flake.modules.nixos.nix-cache-server =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.services.onepassword-secrets) secretPaths;
    in
    {
      imports = [ "${inputs.niks3}/nix/nixosModules/niks3.nix" ];

      # Mullvad relays drop Cloudflare Tunnel port 7844; bypass it with Mullvad's marks
      networking.nftables = lib.mkIf config.services.mullvad-vpn.enable {
        enable = true;
        tables.mullvad-cloudflared = {
          family = "inet";
          content = ''
            chain output {
              type route hook output priority -100; policy accept;
              ip daddr { 198.41.192.0/24, 198.41.200.0/24 } meta l4proto { tcp, udp } th dport 7844 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
              ip6 daddr 2606:4700:a0::/48 meta l4proto { tcp, udp } th dport 7844 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
            }
            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              ip daddr { 198.41.192.0/24, 198.41.200.0/24 } meta l4proto { tcp, udp } th dport 7844 ct mark 0x00000f41 masquerade
              ip6 daddr 2606:4700:a0::/48 meta l4proto { tcp, udp } th dport 7844 ct mark 0x00000f41 masquerade
            }
          '';
        };
      };

      services = {
        onepassword-secrets.secrets = {
          niks3KeyId = mkNiks3Secret "key_id";
          niks3AppKey = mkNiks3Secret "app_key";
          niks3ApiToken = mkNiks3Secret "api_token";
          niks3SigningKey = mkNiks3Secret "signing_key";
          niks3TunnelCredentials = mkOpSecret {
            service = "niks3-tunnel";
            field = "credentials";
            owner = "root";
            services = [ "cloudflared-tunnel-${tunnelId}" ];
          };
        };

        niks3 = {
          enable = true;
          package = pkgs.niks3;
          serverPackage = pkgs.niks3;
          httpAddr = "127.0.0.1:5751";
          cacheUrl = "https://cache.hcentner.dev";
          serverUrl = "https://niks3.hcentner.dev";
          priority = 50;
          gc.olderThan = "720h";
          apiTokenFile = secretPaths.niks3ApiToken;
          signKeyFiles = [ secretPaths.niks3SigningKey ];
          s3 = {
            endpoint = "s3.us-east-005.backblazeb2.com";
            bucket = "hcentner-nix-cache";
            region = "us-east-005";
            accessKeyFile = secretPaths.niks3KeyId;
            secretKeyFile = secretPaths.niks3AppKey;
          };
          oidc.providers.github = {
            issuer = "https://token.actions.githubusercontent.com";
            audience = "https://niks3.hcentner.dev";
            boundClaims = {
              repository = [ "HarrisonCentner/nixconfig" ];
              ref = [ "refs/heads/master" ];
            };
            scopes = [ "write" ];
            pins = [
              "rwzfs"
              "zylphia"
            ];
          };
        };

        cloudflared = {
          enable = true;
          tunnels.${tunnelId} = {
            credentialsFile = secretPaths.niks3TunnelCredentials;
            default = "http_status:404";
            ingress."niks3.hcentner.dev" = {
              service = "http://127.0.0.1:5751";
              path = "^/api/";
            };
          };
        };
      };
    };
}
