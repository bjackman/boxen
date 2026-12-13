{
  pkgs,
  config,
  lib,
  ...
}:
{
  imports = [
    ./homelab-ctrl.nix
    ./pc.nix
  ];

  bjackman.nix-warmups = [
    "github:bjackman/limmat-kernel-nix/master#devShells.${pkgs.stdenv.hostPlatform.system}.kernel"
    "github:bjackman/boxen/master#nixosConfigurations.norte.config.system.build.toplevel"
    # The deploy-rs deployment requires some Aarch64 Rust binary which means we
    # have to compile the cross-rustc lol.
    "github:bjackman/boxen/master#deploy.nodes.norte.profiles.system.path"
  ];

  # https://wiki.nixos.org/wiki/Zed#Remote_server
  home.file.".zed_server" = {
    source = "${pkgs.zed-editor.remote_server}/bin";
    recursive = true;
  };

  home.packages = with pkgs; [
    btop-cuda
    mixxx
  ];

  bjackman.waybar.showKeyboardLayout = true;

  wayland.windowManager.sway.config = {
    input."*".xkb_layout = "us,ch";
    input."type:pointer".pointer_accel = "0.5";
    keybindings =
      let
        mod = config.wayland.windowManager.sway.config.modifier;
      in
      {
        "${mod}+space" = lib.mkForce "input type:keyboard xkb_switch_layout next";
      };
  };
}
