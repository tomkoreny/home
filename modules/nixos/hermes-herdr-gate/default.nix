# Lets the Hermes agent (homelab cluster) drive this host's herdr agents over
# SSH, so Tom can list, prompt and answer his OMP agents from Matrix; and, with
# `car.enable`, the car's display (car-display on the car's Raspberry Pi) follow
# the agents in herdr-core, reply to them and start new OMP sessions.
#
# Each key is pinned to a forced command: no shell, no forwarding, each call
# logged. Hermes' gate (gate.py) allows an allowlist of herdr subcommands and
# logs to ~/.local/state/herdr-hermes-gate/log.jsonl. A command that starts
# with `herdr-core` or `hc` goes to herdr-core instead, the server the Herdr
# app's terminals run in (modules/home/herdr-app), under a second allowlist:
# Hermes may prompt existing local OMP threads and manage sessions it starts.
# `tern` is Tern (modules/home/tern) with the gate's own verbs and the same
# rights, on this machine and, with `--on macos` and `--on terka`, on Tom's and
# Terka's Mac over the macos-ygg and terka-ygg ssh aliases of this account: no
# Mac holds a key of Hermes'.
# See gate.py for the lists. The car's gate (car_gate.py) speaks only
# herdr-core, and allows five requests: list the agents, read one's screen,
# send one a line, mark one seen, and start OMP in an existing space of the
# Herdr app, on the machine and in the folder of that space's agents; no
# keystrokes, no `--force`. It logs to ~/.local/state/herdr-car-gate/log.jsonl.
# The tests run both gates' herdr-core requests against a private core:
#
#   python3 -B modules/nixos/hermes-herdr-gate/test_gate.py
#
# Like the Authentik RAC key, Hermes' key is accepted only from the Talos node
# addresses that cluster pods leave from. The car's key is accepted only from
# the Pi's Yggdrasil address, which Yggdrasil binds to the Pi's own key.
# Prompting an OMP agent still means that agent can run anything as Tom; the
# gates limit what Hermes and the car can do directly, not what OMP does.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.nixos.hermes-herdr-gate;
  common = import ../../../lib/common { };

  # Same herdr the Home Manager session-management module installs.
  herdr = lib.getExe inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # Same herdr-core the Home Manager herdr-app module installs, so the gates
  # speak the running core's version.
  herdrCore = lib.getExe' (pkgs.callPackage ../../home/herdr-app/core.nix { }) "herdr-core";

  # The OMP the user's Home Manager profile installs. herdr-core is handed
  # this path, not the word: a herdr-core template named `omp` would
  # otherwise run in its place. The car's gate starts it the same way on this
  # machine, and the word `omp` on the others.
  omp = lib.getExe config.home-manager.users.${cfg.user}.programs.omp.package;

  # gate.py with the programs it may run filled in. Tern and the OMP it starts
  # come from the user's profile, so they are the running Tern's version.
  gateSource =
    builtins.replaceStrings
      [ "@herdr@" "@herdr_core@" "@omp@" "@ssh@" "@profile@" ]
      [
        herdr
        herdrCore
        omp
        (lib.getExe' pkgs.openssh "ssh")
        config.home-manager.users.${cfg.user}.home.profileDirectory
      ]
      (builtins.readFile ./gate.py);

  gate = pkgs.writers.writePython3Bin "herdr-hermes-gate" {
    flakeIgnore = [ "E501" ];
  } gateSource;

  carGate =
    pkgs.writers.writePython3Bin "herdr-car-gate"
      {
        flakeIgnore = [ "E501" ];
      }
      (
        builtins.replaceStrings [ "@herdr_core@" "@omp@" ] [ herdrCore omp ] (
          builtins.readFile ./car_gate.py
        )
      );
in
{
  options.tomkoreny.nixos.hermes-herdr-gate = {
    enable = lib.mkEnableOption "Hermes access to herdr through an SSH forced command";

    user = lib.mkOption {
      type = lib.types.str;
      default = common.user.name;
      description = "Account whose herdr server Hermes and the car drive.";
    };

    publicKey = lib.mkOption {
      type = lib.types.str;
      default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINbRxH2iE1f/bYZWu8EBMDOlafnX3cznjY02GMYNega8 hermes-herdr@proxmox-lab";
      description = "Hermes' key; the private half is ~/.ssh/id_ed25519_herdr_hermes in the Hermes sandbox home.";
    };

    fromAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "10.11.0.10"
        "10.11.0.11"
      ];
      description = "Source addresses the key is accepted from (Talos nodes).";
    };

    # No defaults: enabling the car without its real key and address fails
    # evaluation instead of authorizing a placeholder. The car is part of the
    # gate: switching `enable` off withdraws its key too.
    car = {
      enable = lib.mkEnableOption "the car display's access to herdr-core (list, read, reply, mark seen, start OMP) through an SSH forced command";

      publicKey = lib.mkOption {
        type = lib.types.strMatching "ssh-ed25519 [A-Za-z0-9+/]+=*( [^\n]*)?";
        example = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA… car-display@pi";
        description = "The car's key, one line: the Pi's /var/lib/car-display/agents.key.pub (car-display's README, Agents).";
      };

      fromAddresses = lib.mkOption {
        type = lib.types.nonEmptyListOf (lib.types.strMatching "[0-9A-Fa-f:./]+");
        example = [ "200:1234:5678:9abc:def0:1234:5678:9abc" ];
        description = "Source addresses the car's key is accepted from: the Pi's Yggdrasil address (`sudo yggdrasilctl getself` on the Pi).";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      users.users.${cfg.user}.openssh.authorizedKeys.keys = [
        ''from="${lib.concatStringsSep "," cfg.fromAddresses}",restrict,command="${gate}/bin/herdr-hermes-gate" ${cfg.publicKey}''
      ];
    })
    (lib.mkIf (cfg.enable && cfg.car.enable) {
      users.users.${cfg.user}.openssh.authorizedKeys.keys = [
        ''from="${lib.concatStringsSep "," cfg.car.fromAddresses}",restrict,command="${carGate}/bin/herdr-car-gate" ${cfg.car.publicKey}''
      ];
    })
  ];
}
