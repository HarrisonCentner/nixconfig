{
  description = "Configs for my nixos & nix-darwin systems using dendritic nix.";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    nixpkgs-small.url = "https://channels.nixos.org/nixos-unstable-small/nixexprs.tar.xz";
    nix-darwin = {
      url = "github:LnL7/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    import-tree.url = "github:vic/import-tree";
    systems.url = "github:nix-systems/default";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
        systems.follows = "systems";
      };
    };
    # no follows so we hit the noctalia-shell cachix
    noctalia.url = "github:noctalia-dev/noctalia-shell";
    sbox.url = "github:DavHau/sbox";
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    opnix = {
      url = "github:brizzbuzz/opnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixflix = {
      url = "github:kiriwalawren/nixflix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-mineral = {
      url = "github:cynicsketch/nix-mineral";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # no follows and same rev as boybox, so they share one 5.7 GiB toolchain
    ghc-wasm-meta.url = "github:haskell-wasm/ghc-wasm-meta/ce5f7dd003ad25c42dcbdb5d07ca2387ad0ddf93";
    # only for its NixOS module and test helpers; the packages come from nixpkgs
    niks3 = {
      url = "github:Mic92/niks3/v1.19.0";
      flake = false;
    };
    iets = {
      url = "github:numtide/iets";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sparkyfitness = {
      url = "github:CodeWithCJ/SparkyFitness/v1.11.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    superdirt = {
      url = "git+https://codeberg.org/musikinformatik/SuperDirt";
      flake = false;
    };
    vowel = {
      url = "github:supercollider-quarks/Vowel";
      flake = false;
    };
    dirt-samples = {
      url = "github:tidalcycles/Dirt-Samples";
      flake = false;
    };
    # Floats to the newest release; `nix flake update apple-color-emoji` bumps it.
    apple-color-emoji = {
      url = "file+https://github.com/samuelngs/apple-emoji-ttf/releases/latest/download/AppleColorEmoji-Linux.ttf";
      flake = false;
    };
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        (inputs.import-tree [
          ./modules
          ./hosts
          ./tests
        ])
      ];
      _module.args.rootPath = ./.;
    };
}
