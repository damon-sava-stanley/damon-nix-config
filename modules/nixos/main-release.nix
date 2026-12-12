# Main is the release authority for both external and Work-published app changes.
{ config, lib, pkgs, remote-zettel, remote-zettel-software, ... }:
let
  app = config.services.remote-zettel;
  instance = app.repositoryInstances.remote-zettel;
  state = "/var/lib/remote-zettel-main-release";
  cache = "/var/cache/remote-zettel-main-release";
  profile = "/nix/var/nix/profiles/remote-zettel-main-${instance.epoch}";
  recipe = pkgs.writeText "remote-zettel-main-package.nix" ''
    { revision }:
    import ${remote-zettel.outPath}/nix/remote-zettel-package.nix {
      pkgs = import ${pkgs.path} { system = "x86_64-linux"; };
      applicationRevision = revision;
      applicationSource = builtins.fetchGit {
        url = "file://${cache}/main.git"; ref = "main"; rev = revision;
      };
    }
  '';
  settings = {
    inherit recipe profile;
    repository = instance.repository;
    base = instance.baseCommitFile;
    source = instance.sourceRepository;
    publisher = instance.publication.publisherStorePath;
    sshFile = instance.publication.sshConfigurationFile;
    fallback = toString app.package;
    path = lib.makeBinPath [ pkgs.git pkgs.coreutils pkgs.nix ];
    git = "${pkgs.git}/bin/git";
    mktemp = "${pkgs.coreutils}/bin/mktemp";
    rm = "${pkgs.coreutils}/bin/rm";
    head = "${pkgs.coreutils}/bin/head";
    socat = "${pkgs.socat}/bin/socat";
    nixEnv = "${pkgs.nix}/bin/nix-env";
    nixBuild = "${pkgs.nix}/bin/nix-build";
    systemctl = "${pkgs.systemd}/bin/systemctl";
    port = lib.toInt config.systemd.services.remote-zettel.environment.PORT;
    privateAdapter = ../../scripts/remote-zettel-private-deployment.py;
    adapter = remote-zettel-software.outPath + "/scripts/nixos-deployment-adapter.py";
    controller = remote-zettel-software.outPath + "/scripts/work-deployment-controller.py";
  };
  policyDigest = builtins.hashString "sha256" (builtins.toJSON {
    inherit (settings) repository recipe base publisher;
    implementation = ../../scripts/main-release.py;
  });
  manifest = pkgs.writeText "remote-zettel-main-release.json" (builtins.toJSON (settings // { inherit policyDigest; }));
  status = pkgs.writeText "remote-zettel-main-status.mjs" ''
    import { readFileSync } from 'node:fs';
    import { listenDeploymentStatus } from '${app.selfDeployment.automatic.package}/lib/remote-zettel/src/work/deployment-status.js';
    await listenDeploymentStatus('/run/remote-zettel-self-deployment/status.sock', () => {
      try { return JSON.parse(readFileSync('${state}/status.json', 'utf8')); }
      catch (error) {
        if (error.code !== 'ENOENT') throw error;
        return { version: 1, repository: '${instance.repository}', target: 'deeley',
          policyDigest: '${policyDigest}', desiredRevision: null, publishedRevision: null,
          runningRevision: null, observedAt: null, updatedAt: new Date().toISOString(), state: 'waiting', error: null };
      }
    });
  '';
  launch = pkgs.writeShellScript "remote-zettel-main-launch" ''
    if test -L ${profile}; then exec ${profile}/bin/remote-zettel; fi
    exec ${app.package}/bin/remote-zettel
  '';
in {
  users.users.remote-zettel-fetch = { isSystemUser = true; group = "remote-zettel-fetch"; };
  users.groups.remote-zettel-fetch = {};
  systemd.tmpfiles.rules = [ "d ${cache} 0700 remote-zettel-fetch remote-zettel-fetch -" ];
  systemd.services.remote-zettel.serviceConfig.ExecStart = lib.mkForce (toString launch);
  # Keep the existing read-only Work status protocol and its app UID proxy.
  # Retire both whole-host activation entry points on this generation.
  systemd.services.remote-zettel-self-deployment.enable = false;
  systemd.services.remote-zettel-deployment-bridge.enable = false;
    systemd.services.remote-zettel-deployment-status = {
      description = "UID-authenticated read-only Work deployment status";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        User = "root"; Group = app.selfDeployment.automatic.statusClientUser; UMask = "0077";
        RuntimeDirectory = "remote-zettel-deployment-status"; RuntimeDirectoryMode = "0750";
        ExecStart = lib.escapeShellArgs [ "${pkgs.python3}/bin/python3" "-I" "${remote-zettel-software.outPath}/scripts/deployment-status-proxy.py"
          "--socket" "/run/remote-zettel-deployment-status/read.sock" "--backend" "/run/remote-zettel-self-deployment/status.sock" "--client-uid" (toString app.selfDeployment.automatic.statusClientUid) ];
        PrivateNetwork = true; RestrictAddressFamilies = [ "AF_UNIX" ];
        ProtectSystem = "strict"; ProtectHome = true; PrivateTmp = true; PrivateDevices = true;
        NoNewPrivileges = true; CapabilityBoundingSet = "";
        MemoryMax = "128M"; TasksMax = 32; LimitNOFILE = 128;
        Restart = "on-failure"; RestartSec = 5; KillMode = "control-group";
        StandardOutput = "null";
      };
    };
  systemd.services.remote-zettel.environment.WORK_DEPLOYMENT_STATUS_JSON = builtins.toJSON [{
    inherit (app.selfDeployment) repository target;
    socketPath = "/run/remote-zettel-deployment-status/read.sock";
    serverUid = 0;
  }];
  systemd.services.remote-zettel-main-status = {
    wantedBy = [ "multi-user.target" ];
    conflicts = [ "remote-zettel-deployment-bridge.service" ];
    after = [ "remote-zettel-deployment-bridge.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.nodejs_24}/bin/node ${status}";
      RuntimeDirectory = "remote-zettel-self-deployment";
      RuntimeDirectoryMode = "0700";
      Restart = "on-failure";
    };
  };
  systemd.services.remote-zettel-main-release = {
    wants = [ "network-online.target" ];
    after = [ "network-online.target" "remote-zettel-main-status.service" "remote-zettel.service" ];
    requires = [ "remote-zettel-main-status.service" ];
    unitConfig.ConditionPathExists = "!/var/lib/remote-zettel-self-deployment/operator-recovery";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${../../scripts/main-release.py} ${manifest}";
      StateDirectory = "remote-zettel-main-release";
      StateDirectoryMode = "0700";
      TimeoutStartSec = "30min";
      KillMode = "control-group";
      UMask = "0077";
    };
  };
  systemd.timers.remote-zettel-main-release = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnBootSec = "20s"; OnUnitInactiveSec = "20s"; AccuracySec = "1s"; };
  };
}
