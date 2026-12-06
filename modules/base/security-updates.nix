{ inputs, ... }:
let
  # nixpkgs-unstable trails master by days; these leaf apps take fixes from the faster channel
  overlay = _: prev: {
    inherit (inputs.nixpkgs-small.legacyPackages.${prev.stdenv.hostPlatform.system})
      mullvad
      mullvad-vpn
      tailscale
      ungoogled-chromium
      ;
  };
in
{
  flake.modules.nixos.base.nixpkgs.overlays = [ overlay ];
  flake.modules.homeManager.base.nixpkgs.overlays = [ overlay ];
}
