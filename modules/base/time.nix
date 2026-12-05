{
  flake.modules.nixos.base =
    { lib, config, ... }:
    let
      timeZones = {
        "New York" = "America/New_York";
        "Helsinki" = "Europe/Helsinki";
        "Munich" = "Europe/Berlin";
        "Stockholm" = "Europe/Stockholm";
        "Paris" = "Europe/Paris";
        "London" = "Europe/London";
        "Los Angeles" = "America/Los_Angeles";
        "Chicago" = "America/Chicago";
        "Reykjavik" = "Atlantic/Reykjavik";
        "Rome" = "Europe/Rome";
        "Barcelona" = "Europe/Madrid";
        "Lisbon" = "Europe/Lisbon";
      };
    in
    {
      options.location.address = lib.mkOption {
        type = lib.types.enum (lib.attrNames timeZones);
        default = "New York";
      };

      config.time.timeZone = timeZones.${config.location.address};
    };
}
