{
  description = "NixOS Flake";

  inputs = {
    # We use the stable NixOS channel as our main input
    nixpkgs.url = "https://channels.nixos.org/nixos-26.11/nixexprs.tar.zst";
    nixpkgs-unstable.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    # Used for Zotero only: the last version based on a Firefox built by
    # nixpkgs. Zotero 10 in NixOS 26.11 bundles Mozilla's binary of Firefox
    # ESR 140 instead, marked as unfree and insecure (end of life), and is thus
    # not in the binary cache. This version is based on the same end-of-life
    # Firefox ESR 140, so it is no more secure, but it doesn't need compiling.
    # To remove once nixpkgs has Zotero 11, based on Firefox ESR 153.
    nixpkgs-zotero.url = "https://releases.nixos.org/nixos/26.05/nixos-26.05.12707.718f670e8453/nixexprs.tar.xz";
    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    impermanence.url = "github:nix-community/impermanence";
    impermanence.inputs.nixpkgs.follows = "nixpkgs";
    impermanence.inputs.home-manager.follows = "home-manager";
    vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    vscode-extensions.inputs.nixpkgs.follows = "nixpkgs";
    # The personal assistant's NixOS module (assistant.nix), from the main
    # branch of its local repository: `nix flake update assistant` after a
    # change of the module there. Its code itself runs from the deployed
    # checkout. Only fetched when a host imports assistant.nix.
    assistant.url = "git+ssh://git@gitlab.enst.fr/theo.zimmermann/assistant.git?ref=main";
    assistant.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      nixpkgs-zotero,
      home-manager,
      impermanence,
      ...
    }@inputs:
    let
      theo = {
        name = "theo";
        description = "Théo Zimmermann";
      };
      cecile = {
        name = "cecile";
        description = "Cécile";
      };
      unstable = nixpkgs-unstable.legacyPackages.x86_64-linux;
      # Use the latest possible version of non-free packages
      unfree-stable =
        (import nixpkgs {
          system = "x86_64-linux";
          config.allowUnfree = true;
        }).pkgs;
      unfree-unstable =
        (import nixpkgs-unstable {
          system = "x86_64-linux";
          config.allowUnfree = true;
        }).pkgs;
      system = "x86_64-linux";
      # Make all inputs available in the NixOS modules, plus the alternative
      # package sets (unstable / unfree), which some hosts need at the system
      # level (e.g. CUDA-enabled packages).
      specialArgs = inputs // {
        inherit unstable unfree-stable unfree-unstable;
        pinned-zotero = nixpkgs-zotero.legacyPackages.${system}.zotero;
        # Default model of the on-demand llama.cpp router on dell-precision,
        # which its clients (OpenClaw) must name in their requests. This
        # is the name the router gives it in its cache (see
        # dell-precision-theo.nix), not the one used to download it.
        llamaLargeModel = "unsloth/Qwen4-35B-A3B-GGUF:IQ3_XXS";
      };
      # Define the modules that are imported in every configuration
      commonModules = [
        ./nixos-tags.nix
        { system.nixos.tags = [ (self.shortRev or self.dirtyShortRev) ]; }
        home-manager.nixosModules.home-manager
        impermanence.nixosModules.impermanence
      ];
      # Generate a NixOS module for a list of { user, stateVersion } pairs
      mkUsersModule = entries: {
        home-manager.users = builtins.listToAttrs (
          map (
            { user, stateVersion }:
            {
              name = user.name;
              value = import ./home-${user.name}.nix {
                inherit
                  stateVersion
                  unstable
                  unfree-stable
                  unfree-unstable
                  ;
              };
            }
          ) entries
        );
        users.extraUsers = builtins.listToAttrs (
          map (
            { user, ... }:
            {
              name = user.name;
              value = {
                isNormalUser = true;
                home = "/home/${user.name}";
                description = user.description;
                # To allow normal-user to run various virtualization methods, broadcast a wifi network, and control backlight
                extraGroups = [
                  "docker"
                  "libvirtd"
                  "networkmanager"
                  "user-with-access-to-virtualbox"
                  "video"
                  "wheel"
                ];
              };
            }
          ) entries
        );
      };
    in
    {
      packages.${system}.notes-tools = nixpkgs.legacyPackages.${system}.callPackage ./notes { };
      checks.${system} = self.packages.${system}.notes-tools.tests // {
        notes-bare-guard = import ./tests/notes-bare-guard.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };
      };

      nixosConfigurations = {
        "telecom-laptop-theo" = nixpkgs.lib.nixosSystem {
          inherit system specialArgs;
          modules = commonModules ++ [
            ./telecom-laptop-theo.nix
            ./telecom-printers.nix
            (import ./configuration-base.nix {
              hostName = "telecom-laptop-theo";
              stateVersion = "22.05";
              user = theo;
            })
            (mkUsersModule [
              {
                user = theo;
                stateVersion = "23.05";
              }
              {
                user = cecile;
                stateVersion = "25.11";
              }
            ])
            { services.xserver.desktopManager.xfce.enable = true; }
          ];
        };
        "hp-elitebook-theo" = nixpkgs.lib.nixosSystem {
          inherit system specialArgs;
          modules = commonModules ++ [
            ./hp-elitebook-theo.nix
            (import ./configuration-base.nix {
              hostName = "hp-elitebook-theo";
              stateVersion = "16.09";
              user = theo;
            })
            (mkUsersModule [
              {
                user = theo;
                stateVersion = "23.05";
              }
              {
                user = cecile;
                stateVersion = "25.11";
              }
            ])
            { services.xserver.desktopManager.xfce.enable = true; }
          ];
        };
        "dell-precision-theo" = nixpkgs.lib.nixosSystem {
          inherit system specialArgs;
          modules = commonModules ++ [
            ./dell-precision-theo.nix
            ./telecom-printers.nix
            (import ./configuration-base.nix {
              hostName = "dell-precision-theo";
              stateVersion = "26.05";
              user = theo;
            })
            (mkUsersModule [
              {
                user = theo;
                stateVersion = "26.05";
              }
            ])
          ];
        };
      };
    };
}
