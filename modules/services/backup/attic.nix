{
  flake.modules.nixos.attic = _: {
    tailscaleServices.attic = 5580;

    services.atticd = {
      enable = true;

      # file containing ATTIC_SERVER_TOKEN_HS256_SECRET_BASE64
      environmentFile = "/run/secrets/atticd";

      settings = {
        listen = "[::]:5580";

        database.url = "sqlite:///var/lib/atticd/server.db?mode=rwc";

        storage = {
          type = "s3";
          region = "us-east-1";
          bucket = "attic";
          endpoint = "http://localhost:9000";

          credentials = {
            # sourced from environmentFile via
            # AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY
          };
        };

        chunking = {
          nar-size-threshold = 64 * 1024;
          min-size = 16 * 1024;
          avg-size = 64 * 1024;
          max-size = 256 * 1024;
        };

        compression = {
          type = "zstd";
        };

        garbage-collection = {
          interval = "12 hours";
          default-retention-period = "6 months";
        };
      };
    };
  };
}
