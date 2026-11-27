# App changes must not rebind controller, publisher, or execution authority.
{ pkgs, systemConfig, variants, deploymentHeld ? false }:
let
  app = systemConfig.services.remote-zettel;
  controller = cfg: toString cfg.services.remote-zettel.selfDeployment.controllerConfigurationFile;
  writer = cfg: toString cfg.services.remote-zettel.workPilot.writerDefinitions;
  software = cfg: toString cfg.services.remote-zettel.repositoryInstances.remote-zettel.plan.stateConfiguration;
  command = cfg: unit: cfg.systemd.services.${unit}.serviceConfig.ExecStart;
  epoch = app.repositoryInstances.remote-zettel.epoch;
  stable = cfg: (deploymentHeld || controller cfg == controller systemConfig)
    && writer cfg == writer systemConfig && software cfg == software systemConfig
    && pkgs.lib.all (unit: command cfg unit == command systemConfig unit) ([
      "remote-zettel-work-remote-zettel-${epoch}-pub-owner"
      "remote-zettel-work-epoch-${epoch}-namespace-host"
      "remote-zettel-work-instance-remote-zettel-${epoch}-host"
    ] ++ pkgs.lib.optional (!deploymentHeld) "remote-zettel-deployment-bridge");
  bridge = systemConfig.systemd.services.remote-zettel-deployment-bridge;
in
assert app.softwarePublication.enable && app.repositoryInstances.remote-zettel.publication.enable;
assert app.repositoryInstances.remote-zettel.publication.deploymentEvidence;
assert if deploymentHeld then !app.selfDeployment.enable && !app.selfDeployment.automatic.enable
  && !(systemConfig.systemd.services ? remote-zettel-deployment-bridge)
  && systemConfig.environment.etc ? "remote-zettel-host-software-transition.json"
  else app.selfDeployment.enable && app.selfDeployment.automatic.enable;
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
