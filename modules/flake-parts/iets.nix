{ inputs, ... }:
{
  perSystem =
    { system, ... }:
    {
      packages.iets = inputs.iets.packages.${system}.default;
    };
}
