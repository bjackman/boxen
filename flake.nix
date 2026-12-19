{
  description = "Home Manager configuration of brendan";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    limmat = {
      url = "github:bjackman/limmat";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agenix-template.url = "github:jhillyerd/agenix-template";
    impermanence.url = "github:nix-community/impermanence";
    jellarr = {
      url = "github:bjackman/jellarr/network-settings";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware.url = "github:NixOS/nixos-hardware";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      # Warning: this `follows` might not do anything if we are anyway only
      # using llm-agents via a flake overlay.
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    sashiko = {
      url = "github:bjackman/sashiko?ref=nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agent-skills = {
      url = "github:Kyure-A/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    tvheadend = {
      url = "github:tvheadend/tvheadend";
      flake = false;
    };
    getme = {
      url = "github:tylxr59/getme";
      flake = false;
    };
    flake-parts.url = "github:hercules-ci/flake-parts";
  };
  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { ... }: {
        # We actually build Arm stuff too, but we don't need them as package
        # outputs.
        systems = [ "x86_64-linux" ];
        imports = [
          ./flake_modules/hosts.nix
          ./flake_modules/checks.nix
          ./flake_modules/deploy.nix
          ./flake_modules/formatting.nix
          ./flake_modules/packages.nix
          ./flake_modules/devShells.nix
          inputs.treefmt-nix.flakeModule
        ];
      }
    );
}
