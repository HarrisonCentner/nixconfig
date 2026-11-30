# NixConfig
 
This is my public-facing nixconfig. My real config takes this repo as a flake input and combines with work + security configurations. 

# Explanation

NixOS and nix-darwin system configurations using
[flake-parts](https://github.com/hercules-ci/flake-parts) and
[import-tree](https://github.com/vic/import-tree).

I don't run nix-darwin anymore since I only have intel Macs. So I just put NixOS on them. If you are curious how I previously configured nix darwin hosts you can inspect the git history. 

## Architecture

### Flake-parts modules

Every `.nix` file under `modules/` and `hosts/` is a **flake-parts module**,
which defines NixOS and home-manager modules via `flake.modules.nixos.<name>`
and `flake.modules.homeManager.<name>`.

### Host configs

Host configs in `hosts/` compose modules via imports. Hosts with the prefix
`hosts/nixos/` become `nixosConfigurations`, and `hosts/darwin/` become
`darwinConfigurations`.  The prefix is stripped to form the config name (e.g.,
`hosts/nixos/rwzfs` becomes `nixosConfigurations.rwzfs`).

```nix
# hosts/nixos/rwzfs/default.nix
{
  config,
  ...
}:
{
  flake.modules.nixos."hosts/nixos/rwzfs" = {
    imports = with config.flake.modules.nixos; [
      base
      desktop
      # ...
    ];

    home-manager.users.myuser = {
      imports = with config.flake.modules.homeManager; [
        base
        desktop
        # ...
      ];
    };
  };
}
```

### Directory structure

- `modules/`: Reusable flake-parts modules (nixos + home-manager) 
- `hosts/`: Per-machine host configs that compose modules 
- `tests/`: NixOS tests and scripts


### Secret Management and Provisioning

Secrets are fetched from 1Password with
[opnix](https://github.com/brizzbuzz/opnix). 

### Chromium extensions

ungoogled-chromium has no web store, so extensions are installed by hand:

1. Download the latest release of [chromium-web-store](https://github.com/NeverDecaf/chromium-web-store).
2. Install it as a `.crx` (you may need to download the `.tar` and unpack it).
3. Open the Chrome Web Store and add extensions as usual.

Extended instructions are [here](https://avoidthehack.com/manually-install-extensions-ungoogled-chromium).

## Inspiration

+ [Dendritic Nix](https://dendrix.oeiuwq.com/Dendritic.html) @drupol's
+ [nixconfig](https://github.com/drupol/infra)
