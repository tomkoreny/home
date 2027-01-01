{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
    # Tracks master so `nix flake update` moves it together with the inputs
    # that follow it. A frozen revision broke the scheduled update in October
    # 2026: oh-my-pi started requesting a nightly the pinned overlay predated
    # ("Nightly 2026-10-06 is not available").
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    # Release tag, not a branch: .github/scripts/bump-pins.py rewrites it to
    # the latest GitHub release before the scheduled lock update, so
    # `nix flake update` alone would not move it.
    herdr = {
      url = "github:herdrdev/herdr/v0.9.5";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    komai-src = {
      url = "github:etkecc/komai/v2026.12.22.0";
      flake = false;
    };
    tesseract-src = {
      url = "github:surakin/tesseract/v0.9.11";
      flake = false;
    };
    penguin-mail-src = {
      url = "github:c9dev/penguin-mail/v1.1.4";
      flake = false;
    };
    # Hyprland deliberately does NOT follow our nixpkgs: upstream recommends
    # keeping its dependency pins so the Hyprland Cachix cache hits. Both seats
    # use the new Lua configuration API, so they can follow current main.
    hyprland.url = "github:hyprwm/Hyprland";
    stylix = {
      # Upstream still sets nvf's renamed vim.statusline.lualine.theme, so
      # every evaluation prints a rename warning until
      # nix-community/stylix#2497 merges. Harmless; not worth a fork pin.
      url = "github:danth/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nvf = {
      url = "github:notashelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    omp = {
      url = "github:can1357/oh-my-pi";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    pi2-nvim = {
      url = "github:zgs225/pi2.nvim";
      flake = false;
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";

      # Optional but recommended to limit the size of your system closure.
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    darwin.url = "github:LnL7/nix-darwin";
    darwin.inputs.nixpkgs.follows = "nixpkgs";

    # The Homebrew CLI must be at least as new as the pinned taps: homebrew-core
    # formulae use the InstallSteps DSL (`overwrite:`, `change_dylib_id`,
    # `update_gdk_pixbuf_loaders_cache`), which older brew releases cannot read
    # ("formula is unreadable"). nix-homebrew pins brew itself, so override it
    # and bump this tag whenever homebrew-core/homebrew-cask are updated.
    #
    # It must also match the `brew-src` tag in nix-homebrew's own flake.lock:
    # nix-homebrew's `modules/brew.tail.sh` is a copy of that release's
    # `bin/brew`, and the two halves of brew are not interchangeable (6.0.18's
    # Ruby required `HOMEBREW_ORIGINAL_BREW_FILE`, which the 7.0.4 wrapper no
    # longer exports, so `brew bundle` died during activation).
    brew-src = {
      url = "github:Homebrew/brew/7.0.25";
      flake = false;
    };
    nix-homebrew = {
      url = "github:zhaofengli-wip/nix-homebrew";
      inputs.brew-src.follows = "brew-src";
    };

    # The Mac's Homebrew taps (systems/aarch64-darwin/macos), as inputs so the
    # lock pins them.
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
    # Note: no `inputs.nixpkgs.follows` here — building lan-mouse against
    # nixpkgs-unstable breaks (appstream link failure on darwin) and defeats
    # the lan-mouse.cachix.org binary cache, which is keyed to upstream's pin.
    lan-mouse.url = "github:feschber/lan-mouse";
    # Follows our nixpkgs for SBCL >= 2.6.6: upstream's nixos-26.05 pin ships
    # SBCL 2.6.4, whose fixed static-space address cannot be mapped on
    # macOS 27 ("failed to allocate 1048576 bytes at 0x300100000"), which
    # aborted darwin activation at sync-trampolines. The SBCL 2.6 build
    # failure (hraban/mac-app-util#42) is fixed upstream.
    mac-app-util = {
      url = "github:hraban/mac-app-util";
      inputs.nixpkgs.follows = "nixpkgs";
      # treefmt-nix only backs upstream's formatter and format check, which we
      # never build; without these each copy pinned its own full nixpkgs.
      inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
      inputs.cl-nix-lite.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    };
    puma-rails.url = "github:puma/homebrew-puma";
    puma-rails.flake = false;
    sikarugir-tap = {
      url = "github:Sikarugir-App/homebrew-sikarugir";
      flake = false;
    };

    # Browser-enabled Jellyfin MPV Shim pre-release and the dependency versions
    # it requires. Nixpkgs still packages the older cast-only 2.10.0 release.
    jellyfin-mpv-shim-src = {
      url = "github:jellyfin/jellyfin-mpv-shim/v3.3.0";
      flake = false;
    };
    jellyfin-apiclient-python-src = {
      url = "github:jellyfin/jellyfin-apiclient-python/v1.21.0";
      flake = false;
    };
    python-mpv-jsonipc-src = {
      url = "github:iwalton3/python-mpv-jsonipc/v1.5.0";
      flake = false;
    };
    jellyfin-default-shader-pack-src = {
      url = "github:iwalton3/default-shader-pack/v3.0.0";
      flake = false;
    };

    # GNOME-style skin for the Steam client, loaded through Millennium and
    # recoloured in modules/home/steam-theme. Upstream stopped tagging at v3.1
    # and ships from master, so this follows the branch.
    adwaita-for-steam-src = {
      url = "github:tkashkin/Adwaita-for-Steam";
      flake = false;
    };

    # San Francisco Fonts | Apple Fonts
    apple-fonts.url = "github:Lyndeno/apple-fonts.nix";
    apple-fonts.inputs.nixpkgs.follows = "nixpkgs";

    # Fast-moving AI tools (claude-code, codex, hermes). Deliberately does NOT
    # follow our nixpkgs: upstream builds and tests only against its own pin,
    # and cache.numtide.com (lib/common) holds exactly those builds. Following
    # nixos-unstable took nixos-upgrade down twice, on hermes' dependency pins
    # (2026-10-23) and on a primp that would not build (2026-11-08).
    nix-ai-tools.url = "github:numtide/nix-ai-tools";

    # Rex's prebuilt release flake. The Mac's Rex Beta app updates from the
    # preview channel, so NixOS runs the same build as the Mac.
    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/preview.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      nixpkgs,
      home-manager,
      darwin,
      ...
    }:
    let
      namespace = "tomkoreny";

      # Every directory under modules/<platform>/ is a module; discover them
      # instead of maintaining a list by hand. This is the one convenience
      # Snowfall Lib would have provided, and it does not need Snowfall (or any
      # framework) to get: forgetting to register a new module here used to
      # surface as a baffling "option does not exist" at eval time.
      #
      # NOTE: Nix only sees git-tracked files, so a newly created module still
      # has to be `git add`ed before it is discoverable.
      autoModules =
        dir:
        nixpkgs.lib.mapAttrsToList (name: _: dir + "/${name}") (
          nixpkgs.lib.filterAttrs (_: type: type == "directory") (builtins.readDir dir)
        );

      linuxHome = ./homes/x86_64-linux + "/tom@nixos";
      terkaHome = ./homes/x86_64-linux + "/terka@nixos";
      darwinHome = ./homes/aarch64-darwin + "/tom@macos";

      homeModules = autoModules ./modules/home;

      # mac-app-util can expose Linux packages, but its activation needs dockutil.
      # Import the integration only for Darwin rather than relying on its default.
      sharedHomeModules =
        system:
        nixpkgs.lib.optional (nixpkgs.lib.hasSuffix "-darwin" system) inputs.mac-app-util.homeManagerModules.default
        ++ [
          inputs.omp.homeManagerModules.default
          inputs.stylix.homeModules.stylix
          inputs.sops-nix.homeManagerModules.sops
          inputs.rex.homeManagerModules.default
          ({ lib, ... }: {
            # Reapplying Stylix's package overlays inside Home Manager is
            # incompatible with useGlobalPkgs and causes standalone HM recursion.
            stylix.overlays.enable = lib.mkForce false;

            # `man home-configuration.nix` builds nixpkgs' options.json, which
            # embeds nixpkgs store paths after unsafeDiscardStringContext (see
            # nixos/lib/make-options-doc/default.nix) and warns on every eval,
            # because Home Manager imports nixos/modules/misc/meta.nix by path and
            # does not rewrite those declarations. Nothing repo-side can fix that,
            # and the same reference lives in the online option search.
            manual.manpages.enable = false;
          })
        ]
        ++ homeModules;

      nixosModules = [
        inputs.stylix.nixosModules.stylix
        inputs.lanzaboote.nixosModules.lanzaboote
        home-manager.nixosModules.home-manager
        inputs.sops-nix.nixosModules.sops
      ]
      ++ autoModules ./modules/nixos;

      darwinModules = [
        inputs.nix-homebrew.darwinModules.nix-homebrew
        inputs.stylix.darwinModules.stylix
        inputs.mac-app-util.darwinModules.default
        inputs.sops-nix.darwinModules.sops
        home-manager.darwinModules.home-manager
      ]
      ++ autoModules ./modules/darwin;

      mkPkgs =
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfree = true;
          overlays = [
            (import ./overlays/typescript-language-server.nix)
            (import ./overlays/diff-cover.nix)
          ];
        };

      mkSpecialArgs = system: {
        inherit inputs namespace system;
        target = system;
        format = if nixpkgs.lib.hasSuffix "-darwin" system then "darwin" else "linux";
        virtual = false;
        systems = { };
      };

      mkHome =
        { system, module }:
        let
          pkgs = mkPkgs system;
        in
        home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          # Stylix constructs overlay modules while the module graph is being
          # evaluated, so standalone profiles need pkgs as a special argument
          # rather than via Home Manager's recursive nixpkgs module.
          extraSpecialArgs = (mkSpecialArgs system) // {
            inherit pkgs;
          };
          modules = sharedHomeModules system ++ [ module ];
        };

      homeManagerSystemConfig = system: {
        home-manager = {
          useGlobalPkgs = true;
          useUserPackages = true;
          extraSpecialArgs = mkSpecialArgs system;
          sharedModules = sharedHomeModules system;
        };
      };
    in
    {
      nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = mkSpecialArgs "x86_64-linux";
        modules = nixosModules ++ [
          (homeManagerSystemConfig "x86_64-linux")
          {
            nixpkgs.config.allowUnfree = true;
            # The commit this system was built from; `nixos-version
            # --configuration-revision` prints it.
            system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
            home-manager.users.tom = import linuxHome;
            home-manager.users.terka = import terkaHome;
          }
          ./systems/x86_64-linux/nixos
        ];
      };

      darwinConfigurations.macos = darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        specialArgs = mkSpecialArgs "aarch64-darwin";
        modules = darwinModules ++ [
          (homeManagerSystemConfig "aarch64-darwin")
          {
            nixpkgs.config.allowUnfree = true;
            # The commit this system was built from; `darwin-version
            # --configuration-revision` prints it.
            system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
            home-manager.users.tom = import darwinHome;
          }
          ./systems/aarch64-darwin/macos
        ];
      };

      # Terka's MacBook. Single modules by name, without the rest of
      # darwinModules and without Home Manager: the host file says why.
      darwinConfigurations.terka = darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        specialArgs = mkSpecialArgs "aarch64-darwin";
        modules = [
          # Only for the options privacy-networks names. The host has no secret.
          inputs.sops-nix.darwinModules.sops
          ./modules/darwin/nix-gc
          ./modules/darwin/privacy-networks
          ./modules/darwin/system-upgrade
          ./systems/aarch64-darwin/terka
        ];
      };

      homeConfigurations = {
        "tom@nixos" = mkHome {
          system = "x86_64-linux";
          module = linuxHome;
        };
        "terka@nixos" = mkHome {
          system = "x86_64-linux";
          module = terkaHome;
        };
        "tom@macos" = mkHome {
          system = "aarch64-darwin";
          module = darwinHome;
        };
      };

      formatter = {
        x86_64-linux = (mkPkgs "x86_64-linux").nixfmt;
        aarch64-darwin = (mkPkgs "aarch64-darwin").nixfmt;
      };
    };
}
