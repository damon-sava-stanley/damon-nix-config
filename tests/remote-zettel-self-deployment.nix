# App revisions must preserve the enrolled publisher and Work execution settings.
{ pkgs, systemConfig, variants }:
let
  app = systemConfig.services.remote-zettel;
  writer = cfg: toString cfg.services.remote-zettel.workPilot.writerDefinitions;
  software = cfg: toString cfg.services.remote-zettel.repositoryInstances.remote-zettel.plan.stateConfiguration;
  command = cfg: unit: cfg.systemd.services.${unit}.serviceConfig.ExecStart;
  epoch = app.repositoryInstances.remote-zettel.epoch;
  stable = cfg: writer cfg == writer systemConfig && software cfg == software systemConfig
    && pkgs.lib.all (unit: command cfg unit == command systemConfig unit) [
      "remote-zettel-work-remote-zettel-${epoch}-pub-owner"
      "remote-zettel-work-epoch-${epoch}-namespace-host"
      "remote-zettel-work-instance-remote-zettel-${epoch}-host"
    ];
  bridge = systemConfig.systemd.services.remote-zettel-deployment-bridge;
in
assert app.softwarePublication.enable && app.repositoryInstances.remote-zettel.publication.enable;
assert app.repositoryInstances.remote-zettel.publication.deploymentEvidence;
assert !app.selfDeployment.enable && !app.selfDeployment.automatic.enable;
assert systemConfig.environment.etc ? "remote-zettel-host-software-transition.json";
assert systemConfig.systemd.services.remote-zettel-deployment-status.enable;
assert app.selfDeployment.automatic.owner.ref == "refs/heads/main";
assert app.selfDeployment.automatic.publication.publication.repository == "damon-sava-stanley/remote-zettel";
assert !bridge.enable && !systemConfig.systemd.services.remote-zettel-self-deployment.enable;
assert systemConfig.systemd.services.remote-zettel-main-status.enable;
assert systemConfig.systemd.timers.remote-zettel-main-release.wantedBy == [ "timers.target" ];
assert systemConfig.systemd.services.remote-zettel-main-release.unitConfig.ConditionPathExists
  == "!/var/lib/remote-zettel-self-deployment/operator-recovery";
assert pkgs.lib.all stable variants;
assert toString (builtins.elemAt variants 0).services.remote-zettel.package != toString (builtins.elemAt variants 1).services.remote-zettel.package;
pkgs.runCommandLocal "deeley-self-deployment-policy-invariance" {} ''
  touch "$out"
''
