{
  description = "NixOS configuration for deeley";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    remote-zettel = {
      url = "git+ssh://git@github.com/damon-sava-stanley/remote-zettel.git";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Execution/publisher policy is enrolled independently of web application updates.
    remote-zettel-runtime = {
      url = "path:/nix/store/agalarqc5d5idjwg8q81sil1wnxx86jg-source";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    remote-zettel-software = {
      url = "path:/nix/store/agalarqc5d5idjwg8q81sil1wnxx86jg-source";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    remote-zettel-software-policy = {
      url = "path:/nix/store/agalarqc5d5idjwg8q81sil1wnxx86jg-source";
      flake = false;
    };
    remote-zettel-software-source = {
      url = "path:/nix/store/cfbcja1w9k5zmbsvq4pcg2k14rx9by07-source";
      flake = false;
    };
    dictate-src = {
      url = "github:msf/dictate";
      flake = false;
    };
    citeref-src = {
      url = "github:urtzienriquez/citeref.nvim";
      flake = false;
    };

    papertoy = {
      url = "github:sin-ack/papertoy/8ad06cf9f22c34018859c51b07a3e2d0b8d28701";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      home-manager,
      dictate-src,
      citeref-src,
      remote-zettel,
      remote-zettel-runtime,
      remote-zettel-software,
      remote-zettel-software-policy,
      remote-zettel-software-source,
      papertoy,
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      cloudscapeRenderer = import ./home/damon/packages/cloudscape-renderer.nix {
        inherit papertoy system;
      };
      unstablePkgs = import nixpkgs-unstable {
        inherit system;
        # Zotero's compatible runtime is the upstream Firefox ESR binary.
        config.allowUnfreePredicate = pkg: nixpkgs.lib.getName pkg == "firefox-esr-140-bin-unwrapped";
        # Temporary, explicitly accepted exception for Zotero's HTML-indexing fix.
        # Remove once Zotero ships a supported Mozilla runtime (nixpkgs#561292).
        config.permittedInsecurePackages = [ "firefox-esr-140-bin-unwrapped-140.17.0esr" ];
      };
    in
    {
      packages.${system} = {
        test-app-release = import ./modules/nixos/remote-zettel-app-release-test-operator.nix {
          inherit pkgs; targetConfig = self.nixosConfigurations.deeley.config;
        };
        capture-deployment-host = import ./deployment/capture.nix { inherit pkgs; };
        resume-host-deployment = import ./modules/nixos/remote-zettel-deployment-resume-operator.nix {
          inherit pkgs; targetConfig = self.nixosConfigurations.deeley.config;
        };
        # Retain the original one-time transition and its exact provisional target.
        migrate-host-policy = pkgs.writeShellScriptBin "migrate-host-policy" ''
          exec ${builtins.appendContext "/nix/store/5pncgmmggr3ghdyj5ckkcy5aq4a4dhcs-migrate-host-policy" { "/nix/store/5pncgmmggr3ghdyj5ckkcy5aq4a4dhcs-migrate-host-policy" = { path = true; }; }}/bin/migrate-host-policy "$@"
        '';
        initialize-remote-zettel-deployment = self.nixosConfigurations.deeley.config.system.build.remoteZettelSelfDeploymentInitialize;
        enroll-remote-zettel = import ./modules/nixos/remote-zettel-enrollment-operator.nix {
          inherit pkgs;
          prepared = self.nixosConfigurations.deeley-work-preparation.config;
          active = self.nixosConfigurations.deeley.config;
        };
        cloudscape-renderer = cloudscapeRenderer;
        evenhub-cli = pkgs.callPackage ./home/damon/packages/evenhub-cli.nix { };
      };

      nixosConfigurations.deeley = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit remote-zettel remote-zettel-runtime remote-zettel-software remote-zettel-software-policy remote-zettel-software-source; };

        modules = [
          remote-zettel-software.nixosModules.default
          remote-zettel-software.nixosModules.work-repository-instances
          ./hosts/deeley
          ./deployment/host-policy-transition.nix
          home-manager.nixosModules.home-manager
          {
            nixpkgs.config.allowUnfreePredicate =
              pkg:
              builtins.elem (nixpkgs.lib.getName pkg) [
                "brave"
                "cloudflare-warp"
                "dropbox"
                "evenhub-cli"
                "firefox-bin"
                "firefox-bin-unwrapped"
                "steam"
                "steam-unwrapped"
              ];

            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              extraSpecialArgs = {
                inherit
                  citeref-src
                  dictate-src
                  unstablePkgs
                  cloudscapeRenderer
                  ;
              };
              users.damon = import ./home/damon;
            };
          }
        ];
      };

      nixosConfigurations.deeley-work-preparation = self.nixosConfigurations.deeley.extendModules {
        modules = [ ({ lib, ... }: {
          services.remote-zettel.repositoryInstances.remote-zettel.enableExecution = lib.mkForce false;
        }) ];
      };

      checks.${system} = {
        remote-zettel-main-release = pkgs.runCommandLocal "remote-zettel-main-release-tests" {
          nativeBuildInputs = [ pkgs.git pkgs.socat pkgs.python3 ];
          MAIN_RELEASE_SCRIPT = ./scripts/main-release.py;
        } ''
          python3 ${./tests/main-release.py}
          touch "$out"
        '';

        app-release-source = import ./tests/app-release-test.nix {
          inherit pkgs; targetConfig = self.nixosConfigurations.deeley.config;
        };
        remote-zettel-deployment-resume = import ./tests/resume-host-deployment.nix {
          inherit pkgs; targetConfig = self.nixosConfigurations.deeley.config;
        };
        remote-zettel-private-deployment = pkgs.runCommandLocal "private-deployment-source-tests" {} ''
          export REMOTE_ZETTEL_DEPLOYMENT_SOURCE=${remote-zettel-software.outPath}
          export REMOTE_ZETTEL_PRIVATE_ADAPTER=${./scripts/remote-zettel-private-deployment.py}
          ${pkgs.python3}/bin/python3 ${./tests/remote-zettel-private-deployment.py}
          touch "$out"
        '';
        remote-zettel-self-deployment = let
          variant = revision: (self.nixosConfigurations.deeley.extendModules {
            modules = [ ({ lib, pkgs, ... }: {
              services.remote-zettel.package = lib.mkForce (import (remote-zettel-software + "/nix/remote-zettel-package.nix") {
                inherit pkgs; applicationSource = remote-zettel.outPath; applicationRevision = revision;
              });
            }) ];
          }).config;
        in import ./tests/remote-zettel-self-deployment.nix {
          inherit pkgs; systemConfig = self.nixosConfigurations.deeley.config;
          deploymentHeld = false;
          variants = map variant [ "0000000000000000000000000000000000000000" "1111111111111111111111111111111111111111" ];
        };
        remote-zettel-enrollment = import ./tests/remote-zettel-enrollment.nix { inherit pkgs; };
        remote-zettel-source = import ./tests/remote-zettel-source.nix {
          inherit pkgs;
          tool = self.nixosConfigurations.deeley.config.system.build.remoteZettelSoftwareSourceCommission;
          baseCommit = self.nixosConfigurations.deeley.config.services.remote-zettel.repositoryInstances.remote-zettel.baseCommit;
          sourcePath = self.nixosConfigurations.deeley.config.services.remote-zettel.repositoryInstances.remote-zettel.sourceRepository;
          sourceState = builtins.dirOf self.nixosConfigurations.deeley.config.services.remote-zettel.repositoryInstances.remote-zettel.baseCommitFile;
          sourcePolicy = "/var/lib/remote-zettel-software-source-policy-host-20261119/source-pin.json";
          sourceSnapshot = remote-zettel-software-source.outPath;
          runtimeSource = remote-zettel-software-policy.outPath;
        };
        cloudscape = import ./tests/cloudscape.nix {
          inherit pkgs cloudscapeRenderer;
          homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
        };
        power-policy =
          let
            cfg = self.nixosConfigurations.deeley.config;
          in
          assert cfg.services.logind.settings.Login.HandleLidSwitch == "ignore";
          assert cfg.systemd.sleep.settings.Sleep.HibernateDelaySec == "5min";
          assert cfg.systemd.sleep.settings.Sleep.HibernateOnACPower == false;
          assert cfg.services.logind.settings.Login.HandleLidSwitchExternalPower == "ignore";
          assert cfg.services.logind.settings.Login.HandleLidSwitchDocked == "ignore";
          assert !(cfg.systemd.services ? power-policy);
          assert
            cfg.home-manager.users.damon.systemd.user.services.power-policy-idle.Service.ExecStart
            == [ "/run/current-system/sw/bin/power-policy --idle-wait" ];
          assert builtins.any (
            timeout:
            timeout.timeout == 1800
            && nixpkgs.lib.hasInfix "start power-policy-idle.service" timeout.command
            && nixpkgs.lib.hasInfix "stop power-policy-idle.service" timeout.resumeCommand
          ) cfg.home-manager.users.damon.services.swayidle.timeouts;
          pkgs.runCommandLocal "power-policy-test" { nativeBuildInputs = [ pkgs.python3 ]; } ''
            mkdir -p scripts tests
            cp ${./scripts/power-policy.py} scripts/power-policy.py
            cp ${./tests/power-policy.py} tests/power-policy.py
            python3 tests/power-policy.py
            touch "$out"
          '';
        work-backup = import ./tests/work-backup.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
          systemConfig = self.nixosConfigurations.deeley.config;
          enabledSystemConfig =
            (self.nixosConfigurations.deeley.extendModules {
              modules = [ { services.remote-zettel-work-backup.enable = nixpkgs.lib.mkForce true; } ];
            }).config;
        };
        work-backup-vm = import ./tests/work-backup-vm.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
        };
        note-checkpoint-bridge-vm = import ./tests/note-checkpoint-bridge-vm.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
        };
        note-checkpoint-bridge = import ./tests/note-checkpoint-bridge.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
          systemConfig =
            (self.nixosConfigurations.deeley.extendModules {
              modules = [ { services.zettel-checkpoint-bridge.enable = true; } ];
            }).config;
        };
        note-checkpoint = import ./tests/note-checkpoint.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
          systemConfig = self.nixosConfigurations.deeley.config;
        };
        even-device = import ./tests/even-device.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
          systemConfig = self.nixosConfigurations.deeley.config;
          expectedRevision = remote-zettel.rev;
        };
        work-pilot = import ./tests/work-pilot.nix {
          inherit pkgs;
          lib = nixpkgs.lib;
          systemConfig = self.nixosConfigurations.deeley.config;
          webPackage = import ./modules/nixos/packages/remote-zettel-even.nix {
            package = remote-zettel.packages.${system}.default;
          };
          runtimePackage = remote-zettel-runtime.packages.${system}.default;
          runtimeSource = remote-zettel-runtime.outPath;
        };
        deeley = self.nixosConfigurations.deeley.config.system.build.toplevel;
        fish-shell =
          let
            systemConfig = self.nixosConfigurations.deeley.config;
            homeConfig = systemConfig.home-manager.users.damon;
          in
          pkgs.runCommandLocal "fish-shell-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              DAMON_SHELL_PACKAGE = nixpkgs.lib.getName systemConfig.users.users.damon.shell;
              NIXOS_FISH_ENABLED = if systemConfig.programs.fish.enable then "true" else "false";
              HOME_FISH_ENABLED = if homeConfig.programs.fish.enable then "true" else "false";
              FISH_PLUGIN_NAMES = builtins.concatStringsSep " " (
                map (plugin: plugin.name) homeConfig.programs.fish.plugins
              );
              STARSHIP_ENABLED = if homeConfig.programs.starship.enable then "true" else "false";
              STARSHIP_FISH_ENABLED =
                if homeConfig.programs.starship.enableFishIntegration then "true" else "false";
            }
            ''
              bash ${./tests/fish-shell.bash}
              touch "$out"
            '';
        brave-extensions =
          let
            homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
          in
          pkgs.runCommandLocal "brave-extensions-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              BRAVE_EXTENSION_IDS = builtins.concatStringsSep " " (
                map (extension: extension.id) homeConfig.programs.chromium.extensions
              );
              HOME_PACKAGE_NAMES = builtins.concatStringsSep " " (
                map nixpkgs.lib.getName homeConfig.home.packages
              );
            }
            ''
              bash ${./tests/brave-extensions.bash}
              touch "$out"
            '';
        zmk-studio =
          let
            systemConfig = self.nixosConfigurations.deeley.config;
            homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
          in
          pkgs.runCommandLocal "zmk-studio-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              HOME_PACKAGE_NAMES = builtins.concatStringsSep " " (
                map nixpkgs.lib.getName homeConfig.home.packages
              );
              DAMON_GROUPS = builtins.concatStringsSep " " systemConfig.users.users.damon.extraGroups;
            }
            ''
              bash ${./tests/zmk-studio.bash}
              touch "$out"
            '';
        zotero-extensions =
          let
            homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
            zoteroPackage = builtins.head (
              builtins.filter (package: nixpkgs.lib.getName package == "zotero") homeConfig.home.packages
            );
          in
          pkgs.runCommandLocal "zotero-extensions-test"
            {
              nativeBuildInputs = [ pkgs.coreutils ];
              ZOTERO_PACKAGE = zoteroPackage;
            }
            ''
              bash ${./tests/zotero-extensions.bash}
              touch "$out"
            '';
        waybar-codex =
          let
            bar =
              self.nixosConfigurations.deeley.config.home-manager.users.damon.programs.waybar.settings.mainBar;
          in
          assert builtins.elem "custom/codex" bar.modules-right;
          assert bar."custom/codex".interval == 300;
          assert bar."custom/codex".return-type == "json";
          pkgs.runCommandLocal "waybar-codex-test"
            {
              nativeBuildInputs = [ pkgs.python3 ];
              CODEX_HELPER = ./home/damon/bin/waybar-codex.py;
            }
            ''
              PYTHONDONTWRITEBYTECODE=1 python3 ${./tests/waybar-codex.py}
              touch "$out"
            '';
        waybar-bluetooth =
          let
            systemConfig = self.nixosConfigurations.deeley.config;
            homeConfig = systemConfig.home-manager.users.damon;
            waybarMain = homeConfig.programs.waybar.settings.mainBar;
          in
          pkgs.runCommandLocal "waybar-bluetooth-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              BLUETOOTH_ENABLED = if systemConfig.hardware.bluetooth.enable then "true" else "false";
              BLUETOOTH_POWER_ON_BOOT = if systemConfig.hardware.bluetooth.powerOnBoot then "true" else "false";
              BLUETOOTH_EXPERIMENTAL =
                if systemConfig.hardware.bluetooth.settings.General.Experimental then "true" else "false";
              MAKO_ENABLED = if homeConfig.services.mako.enable then "true" else "false";
              WAYBAR_RIGHT_MODULES = builtins.concatStringsSep " " waybarMain.modules-right;
              WAYBAR_BLUETOOTH_CLICK = waybarMain.bluetooth.on-click or "unset";
            }
            ''
              bash ${./tests/waybar-bluetooth.bash}
              touch "$out"
            '';
        ghostty-theme-sync =
          pkgs.runCommandLocal "ghostty-theme-sync-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
                pkgs.diffutils
                pkgs.gnugrep
              ];
            }
            ''
              GHOSTTY_SYNC_SCRIPT=${./home/damon/theme-sync/ghostty.sh} \
                bash ${./tests/ghostty-theme-sync.bash}
              touch "$out"
            '';
        flying-toasters =
          pkgs.runCommandLocal "flying-toasters-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
                pkgs.util-linux
              ];
              TOASTERS_SCRIPT = ./home/damon/niri/flying-toasters.sh;
            }
            ''
              bash ${./tests/flying-toasters.bash}
              touch "$out"
            '';
        niri-toggle-monitors =
          pkgs.runCommandLocal "niri-toggle-monitors-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
                pkgs.jq
              ];
              NIRI_TOGGLE_SCRIPT = ./home/damon/niri/toggle-monitors.sh;
            }
            ''
              bash ${./tests/niri-toggle-monitors.bash}
              touch "$out"
            '';
        dictate-config =
          let
            systemConfig = self.nixosConfigurations.deeley.config;
            homeConfig = systemConfig.home-manager.users.damon;
            keyboard =
              systemConfig.services.keyd.keyboards.dictation or {
                ids = [ ];
                settings = { };
              };
            listener =
              homeConfig.systemd.user.services.dictate-key-listener or {
                Install.WantedBy = [ ];
                Service.ExecStart = "unset";
              };
          in
          pkgs.runCommandLocal "dictate-config-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              KEYD_ENABLED = if systemConfig.services.keyd.enable then "true" else "false";
              KEYD_IDS = builtins.concatStringsSep " " keyboard.ids;
              KEYD_RIGHTALT = keyboard.settings.main.rightalt or "unset";
              KEYD_DICTATE_LAYER = if keyboard.settings ? dictate then "true" else "false";
              DAMON_GROUPS = builtins.concatStringsSep " " systemConfig.users.users.damon.extraGroups;
              KEYD_GROUP_DEFINED = if systemConfig.users.groups ? keyd then "true" else "false";
              KEYD_SERVICE_GROUP = systemConfig.systemd.services.keyd.serviceConfig.Group or "unset";
              LISTENER_WANTED_BY = builtins.concatStringsSep " " listener.Install.WantedBy;
              LISTENER_EXEC_START = listener.Service.ExecStart;
            }
            ''
              bash ${./tests/dictate-config.bash}
              touch "$out"
            '';
        dictate-control =
          pkgs.runCommandLocal "dictate-control-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
              ];
              DICTATE_CONTROL_SCRIPT = ./home/damon/dictate/control.sh;
              TEST_BASH = "${pkgs.bash}/bin/bash";
            }
            ''
              bash ${./tests/dictate-control.bash}
              touch "$out"
            '';
        dictate-listener =
          pkgs.runCommandLocal "dictate-listener-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.coreutils
              ];
              DICTATE_LISTENER_SCRIPT = ./home/damon/dictate/listen.sh;
              TEST_BASH = "${pkgs.bash}/bin/bash";
            }
            ''
              bash ${./tests/dictate-listener.bash}
              touch "$out"
            '';
        dictate-runtime =
          let
            homePackages = self.nixosConfigurations.deeley.config.home-manager.users.damon.home.packages;
            dictatePackage = builtins.head (
              builtins.filter (package: nixpkgs.lib.getName package == "dictate") homePackages
            );
            controllerPackage = builtins.head (
              builtins.filter (package: nixpkgs.lib.getName package == "dictate-control") homePackages
            );
          in
          pkgs.runCommandLocal "dictate-runtime-test"
            {
              nativeBuildInputs = [ pkgs.gnugrep ];
            }
            ''
              test -x ${dictatePackage}/bin/dictate
              test -x ${dictatePackage}/bin/whisper-stream
              ${dictatePackage}/bin/dictate --help 2>&1 | grep -F -- "list-devices"
              ${dictatePackage}/bin/whisper-stream --help 2>&1 | grep -F -- "--step"
              grep -F -- "wtype" ${dictatePackage}/bin/dictate
              grep -F -- "ggml-large-v3-turbo-q5_0.bin" ${controllerPackage}/bin/dictate-control
              touch "$out"
            '';
        neovim-roll =
          pkgs.runCommandLocal "neovim-roll-test"
            {
              nativeBuildInputs = [ pkgs.neovim ];
            }
            ''
              ROLL_LUA=${./home/damon/neovim/roll.lua} \
                nvim --headless -u NONE -i NONE -l ${./tests/neovim-roll.lua}
              touch "$out"
            '';
        neovim-marksman =
          let
            homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
          in
          pkgs.runCommandLocal "neovim-marksman-test"
            {
              nativeBuildInputs = [ pkgs.bash ];
              HOME_PACKAGE_NAMES = builtins.concatStringsSep " " (
                map nixpkgs.lib.getName homeConfig.home.packages
              );
              NEOVIM_INIT_LUA = homeConfig.programs.neovim.initLua;
            }
            ''
              bash ${./tests/neovim-marksman.bash}
              touch "$out"
            '';
        neovim-citations =
          let
            homeConfig = self.nixosConfigurations.deeley.config.home-manager.users.damon;
            pluginPackages = map (
              plugin: if builtins.isAttrs plugin && plugin ? plugin then plugin.plugin else plugin
            ) homeConfig.programs.neovim.plugins;
            pluginByName =
              name: builtins.head (builtins.filter (plugin: nixpkgs.lib.getName plugin == name) pluginPackages);
            blinkCmp = pluginByName "blink.cmp";
            citerefNvim = pluginByName "citeref.nvim";
          in
          pkgs.runCommandLocal "neovim-citations-test"
            {
              nativeBuildInputs = [ pkgs.neovim ];
            }
            ''
              CITATIONS_LUA=${./home/damon/neovim/citations.lua} \
                nvim --headless -u NONE -i NONE -l ${./tests/neovim-citations.lua}
              nvim --headless -u NONE -i NONE \
                --cmd "set runtimepath^=${citerefNvim}" \
                --cmd "set runtimepath^=${blinkCmp}" \
                -c 'lua dofile("${./home/damon/neovim/citations.lua}").setup()' \
                +qa
              touch "$out"
            '';
        waybar-lifecycle =
          let
            waybarService =
              self.nixosConfigurations.deeley.config.home-manager.users.damon.systemd.user.services.waybar;
          in
          pkgs.runCommandLocal "waybar-lifecycle-test"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.gnugrep
              ];
              HOME_CONFIG = ./home/damon/default.nix;
              WAYBAR_SWITCH_METHOD =
                if waybarService.Unit.X-SwitchMethod == null then "unset" else waybarService.Unit.X-SwitchMethod;
            }
            ''
              bash ${./tests/waybar-lifecycle.bash}
              touch "$out"
            '';
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          pkgs.nodejs
          pkgs.playwright-driver.browsers
          (pkgs.python3.withPackages (
            pythonPackages: with pythonPackages; [
              playwright
              pytest-playwright
            ]
          ))
        ];

        env = {
          PLAYWRIGHT_BROWSERS_PATH = "${pkgs.playwright-driver.browsers}";
          PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
        };
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
