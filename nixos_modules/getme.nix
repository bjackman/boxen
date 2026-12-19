{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = config.bjackman.ports.getme.port;
  url = "http://127.0.0.1:${toString port}";
in
{
  imports = [
    ./ports.nix
    ./iap.nix
    ./impermanence.nix
  ];

  # Allocating a port would move nix-cache's, which is in other hosts' configs.
  bjackman.ports.getme.fixedPort = 9124;

  bjackman.iap.services.getme = {
    inherit port;
    allowedUsers = [
      "brendan"
      "romy"
    ];
    # For getme for Pebble. getme itself ignores tokens while its accounts are
    # off.
    apiToken = {
      encryptedFilePath = ../secrets/getme-api-token.age;
      path = "/api/*";
    };
  };

  users.users.getme = {
    isSystemUser = true;
    group = "getme";
  };
  users.groups.getme = { };

  systemd.services.getme = {
    description = "Shopping list";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    environment = {
      GETME_ADDR = "127.0.0.1:${toString port}";
      GETME_DATA_DIR = "/var/lib/getme";
    };
    serviceConfig = {
      ExecStart = lib.getExe pkgs.bjackman.getme;
      # Completes the first-run wizard with getme's own accounts off, since the
      # IAP does the authentication. Once set up, getme ignores this.
      ExecStartPost = lib.escapeShellArgs [
        (lib.getExe pkgs.curl)
        "--silent"
        "--show-error"
        "--fail"
        "--output"
        "/dev/null"
        "--retry"
        "10"
        "--retry-delay"
        "1"
        "--retry-connrefused"
        "--data"
        "name=Shopping"
        "--data"
        "protect=open"
        "${url}/setup"
      ];
      User = "getme";
      Group = "getme";
      StateDirectory = "getme";
      StateDirectoryMode = "0700";
      Restart = "on-failure";
      RestartSec = "10s";

      CapabilityBoundingSet = "";
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
        "~@resources"
      ];
      UMask = "0077";
    };
  };

  bjackman.impermanence.extraPersistence.directories = [
    {
      directory = "/var/lib/getme";
      user = "getme";
      group = "getme";
      mode = "0700";
    }
  ];
}
