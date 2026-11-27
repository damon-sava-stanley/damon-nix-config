{ pkgs, lib, remote-zettel, remote-zettel-runtime, ... }:

let
  # Retain the commissioned predecessor definitions for the automatic handoff.
  # Explicit context retains an existing store object without impure storePath
  # lookup. These are enrolled deployment artifacts, not bootstrap downloads.
  retain = path: builtins.appendContext path { "${path}" = { path = true; }; };
  publicationV2Writers = rec {
    type = "derivation";
    name = "epoch-publication-v2-writer-definitions";
    outPath = retain "/nix/store/c75zkanwrvzflbwrns8dsski05m94grn-epoch-publication-v2-writer-definitions";
    outputs = [ "out" ]; outputName = "out"; out = publicationV2Writers;
  };
  previousWriters = rec {
    type = "derivation";
    name = "epoch-task-lifecycle-v1-writer-definitions";
    outPath = retain "/nix/store/v2drdvm9w6rksnh4nwifsyp8yqclg4wr-epoch-task-lifecycle-v1-writer-definitions";
    outputs = [ "out" ]; outputName = "out"; out = previousWriters;
  };
  writingChecks = import (remote-zettel-runtime + /nix/work-writing-checks.nix) {
    inherit pkgs;
    baseCommit = "3689bb4c647704ca4c2d658b3e0e8a839eb6a116";
  };
in
{
  imports = [
    ./remote-zettel-software.nix
    remote-zettel.nixosModules.zotero-sources
    ../../modules/nixos/remote-zettel-software-publication.nix
    ../../modules/nixos/remote-zettel-self-deployment.nix
    ../../modules/nixos/main-release.nix
    ./hardware-configuration.nix
    ../../modules/nixos/base.nix
    ../../modules/nixos/cloudflared.nix
    ../../modules/nixos/graphical.nix
    ../../modules/nixos/power-policy.nix
    ../../modules/nixos/printing.nix
    ../../modules/note-checkpoint-bridge.nix
    ../../modules/nixos/work-backup.nix
  ];

  networking.hostName = "deeley";

  services.fwupd.enable = true;
  services.cloudflare-warp.enable = true;

  # Set the uaccess tag before systemd's seat access rules run.
  services.udev.packages = [
    (pkgs.writeTextFile {
      name = "svalboard-udev-rules";
      destination = "/lib/udev/rules.d/60-svalboard.rules";
      text = ''
        KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="303a", ATTRS{idProduct}=="404[4-9a-d]", MODE="0660", TAG+="uaccess"
      '';
    })
  ];

  services.zettel-checkpoint-bridge.enable = true;
  # Legacy Work backups remain administratively fenced after the v2 cutover.
  services.remote-zettel-work-backup.enable = false;

  # Retain the already commissioned immutable handoff and tools. These paths are
  # referenced by protected configuration outside the Nix store; do not GC them.
  system.extraDependencies = map retain [
    "/nix/store/7n4y6mw8vh407dbndnn8b4yhry84is4r-work-publication-commission"
    "/nix/store/dhzjkx6jp11qay7m8dmk1r0f1ljki6rz-work-publication-v2-provision"
    "/nix/store/4vs84cybhvrb236l607sy7xwn2kwp5fs-deeley-v2-public-handoff"
  ];
  environment.systemPackages = map retain [
    "/nix/store/7n4y6mw8vh407dbndnn8b4yhry84is4r-work-publication-commission"
    "/nix/store/dhzjkx6jp11qay7m8dmk1r0f1ljki6rz-work-publication-v2-provision"
    "/nix/store/sd03fp74ir23v57irgwdqx4f8f9qdxjc-work-candidate-ingest"
  ];

  users.users = {
    remote-zettel.uid = lib.mkForce 989;
    remote-zettel-work-host.uid = lib.mkForce 987;
    agent.uid = lib.mkForce 988;
    remote-zettel-work-importer.uid = 3202;
    remote-zettel-work-check.uid = 3203;
    remote-zettel-work-review.uid = 3204;
    remote-zettel-publisher = { isSystemUser = true; uid = 3205; group = "remote-zettel-publisher"; };
  };
  users.groups = {
    remote-zettel.gid = lib.mkForce 984;
    remote-zettel-work-host.gid = lib.mkForce 979;
    agent.gid = lib.mkForce 981;
    remote-zettel-work.gid = lib.mkForce 980;
    remote-zettel-work-bundle.gid = 3208;
    remote-zettel-work-check.gid = 3203;
    remote-zettel-work-review.gid = 3204;
    remote-zettel-publisher.gid = 3205;
  };

  # Retire only the exact runtime Writing trial override when the persistent
  # service is activated. Leave unrelated Work policy drop-ins in place.
  system.activationScripts.remote-zettel-writing-trial-cleanup = {
    deps = [ "etc" ];
    text = ''
      writing_trial=/run/systemd/system/remote-zettel.service.d/zz-even-writing.conf
      if [ -e "$writing_trial" ] || [ -L "$writing_trial" ]; then
        if [ -L "$writing_trial" ] || [ ! -f "$writing_trial" ]; then
          echo "Writing trial override is not the prepared regular file" >&2
          exit 1
        fi
        writing_trial_hash="$(${pkgs.coreutils}/bin/sha256sum "$writing_trial")"
        if [ "''${writing_trial_hash%% *}" != "888532bcb266c19973e29042cc3f0bf8ac77dafe02856fe65c55bfaeae66919f" ]; then
          echo "Writing trial override changed; inspect before activating" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/rm -- "$writing_trial"
      fi
    '';
  };

  services.remote-zettel = {
    enable = true;
    # The web app includes Even features; the enrolled Work runtime stays pinned.
    package = import ../../modules/nixos/packages/remote-zettel-even.nix {
      package = remote-zettel.packages.${pkgs.stdenv.hostPlatform.system}.default;
    };
    publisherOutcomeService.package = remote-zettel-runtime.packages.${pkgs.stdenv.hostPlatform.system}.default;
    dataRoot = "/home/damon/Dropbox/000_zettelkasten";
    dataOwner = "damon";
    zoteroCollectionKey = "NF87E5JW";
    cloudflareAccess = {
      teamDomain = "late-thunder-9219.cloudflareaccess.com";
      audience = "68d97452fec8a3717afe57ce54949614ed41ea5f5cad9c52b68c988404d255a9";
      publicHostname = "zettel.ss-damon.com";
    };
    # Reuse the existing private grant directory and enrolled browser owner.
    # Individual read/feature/Writing grants still require browser approval.
    evenDeviceReadAccess = {
      enable = true;
      ownerSubjects = [ "9d599c1a-97f1-5159-a7ac-785ff4539de9" ];
    };
    enablePiChat = true;
    noteCheckpointSocket = "/run/zettel-checkpoint/control.sock";
    enableDesktopCapture = true;
    # Fresh agent-approval epoch; the switch drains and retires the previous board.
    workPilot = {
      enable = true;
      enableExecution = true;
      enableContinuation = true;
      enableStructuredInput = true;
      enableChatControl = true;
      chatControlAgentId = "main-chat";
      retiredEpochs.publication-v2 = publicationV2Writers;
      package = remote-zettel-runtime.packages.${pkgs.stdenv.hostPlatform.system}.default;
      runtimeSource = remote-zettel-runtime.outPath;
      epoch = "agent-approval-v1";
      repository = "damon-sava-stanley/ssdamon-stories";
      coordinatorStatePath = "/var/lib/remote-zettel/work/agent-approval-v1/state.sqlite";
      documentsRoot = "/home/damon/Dropbox/agent-workspace-agent-approval-v1";
      baseCommit = "3689bb4c647704ca4c2d658b3e0e8a839eb6a116";
      checkCommand = writingChecks.worktree;
      candidateCheckCommand = writingChecks.candidate;
    };
    reusablePublication.enable = true;
    upgrade = {
      enable = true;
      repositoryId = "ssdamon-stories";
      previous = {
        epoch = "task-lifecycle-v1";
        root = "/var/lib/remote-zettel-task-lifecycle-v1";
        hostRoot = "/var/lib/remote-zettel-work-epoch-task-lifecycle-v1-namespace-host";
        executorRoot = "/var/lib/remote-zettel-work-epoch-task-lifecycle-v1-namespace-executor";
        sourceRepository = "/var/lib/remote-zettel-work-epoch-task-lifecycle-v1-namespace-source";
        sourceStateDirectory = "/var/lib/remote-zettel-task-lifecycle-v1/source-state";
        documentsRoot = "/home/damon/Dropbox/agent-workspace-task-lifecycle-v1";
        coordinatorStatePath = "/var/lib/remote-zettel/work/task-lifecycle-v1/state.sqlite";
        publisherStorePath = "/var/lib/remote-zettel-task-lifecycle-v1/publisher/state.sqlite";
        ingestionDirectory = "/var/lib/remote-zettel-task-lifecycle-v1/ingestion";
        approvalConfigurationFile = "/var/lib/remote-zettel-task-lifecycle-v1/config/approval.json";
        publisherConfigurationFile = "/var/lib/remote-zettel-task-lifecycle-v1/config/operator.json";
        writerDefinitions = previousWriters;
      };
    };
  };

  programs.fish.enable = true;

  # Recover the Framework touchpad when I2C HID stalls after suspend.
  powerManagement.resumeCommands = ''
    ${pkgs.kmod}/bin/modprobe -r i2c_hid_acpi
    ${pkgs.kmod}/bin/modprobe i2c_hid_acpi
  '';

  users.users.damon = {
    # Keep the note-checkpoint user timer running without an interactive login.
    linger = true;
    isNormalUser = true;
    uid = 1000;
    description = "Damon";
    shell = pkgs.fish;
    extraGroups = [
      "dialout"
      "networkmanager"
      "keyd"
      "wheel"
    ];
  };

  # Keep this at the version used for the initial installation.
  system.stateVersion = "26.05";
}
