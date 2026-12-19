{
  pkgs,
  config,
  lib,
  modulesPath,
  nixos-hardware,
  homelab,
  ...
}:
{
  imports = [
    nixos-hardware.nixosModules.raspberry-pi-5
    "${modulesPath}/installer/sd-card/sd-image-aarch64.nix"
    ../brendan.nix
    ../server.nix
    ../slop-probe.nix
    ../slop-deploy.nix
    ../common.nix
    ../users.nix
    ../node-exporter.nix
    ../restic-exporter.nix
    ../iap.nix
    # Need to run {Rad,Son}arr locally so they can do hardlinks
    ../arr.nix
    ../nix-cache.nix
    ./restic-exporter.nix
    ./samba-server.nix
    ./sftp-server.nix
    ./zfs.nix
    # Warning: she doesn't have vewwy much WAM uwu
    # Check https://perses.home.yawn.io/projects/homelab/dashboards/node-exporter-nodes?var-instance=norte
  ];

  networking.hostName = "norte";

  bjackman.nixCache.use = true;

  bjackman.slopDeploy.enable = true;

  zramSwap.enable = true;

  # Build getting stuck at "building man-cache", try disabling that...?
  documentation.man.cache.enable = false;

  # Mainline rather than the vendor kernel so that it and its ZFS module come
  # from cache.nixos.org.
  boot.kernelPackages = pkgs.linuxPackages;

  boot.kernelParams = [
    # Firmware calls, which cpufreq needs, fail unless CMA is in the low 1GiB. The
    # DT has a CMA node to ensure that, but U-Boot rewrites its size with the
    # wrong number of cells so the kernel ignores it.
    "cma=64M@0-1G"
    # With NCQ on, small reads through the Penta SATA HAT's JMB585 intermittently
    # fail ZFS checksums. Others have seen the same:
    # https://forum.radxa.com/t/31393/10
    "libata.force=noncq"
  ];

  # The firmware loads U-Boot, which boots the default entry of
  # /boot/extlinux/extlinux.conf on the root partition. To boot an older
  # generation without a working system, point DEFAULT in that file at an older
  # LABEL. That doesn't help if U-Boot itself is broken, since every generation
  # shares it: for that, put an older u-boot.bin on the FIRMWARE partition.
  hardware.raspberry-pi.firmware = {
    enable = true;
    uboot.enable = true;
  };
  # The installer copies files before replacing them, which needs more headroom
  # than the default 30MiB leaves.
  sdImage.firmwareSize = 1024;
  # The firmware passes on the vendor device tree, but the one patched below is
  # mainline's.
  boot.loader.generic-extlinux-compatible.useGenerationDeviceTree = true;

  fileSystems."/".options = [ "noatime" ];
  # hardware.raspberry-pi.firmware skips the install unless this is a mount
  # point.
  fileSystems."/boot/firmware".options = lib.mkForce [
    "noatime"
    "noauto"
    "x-systemd.automount"
    "x-systemd.idle-timeout=1min"
  ];

  hardware.deviceTree = {
    # norte has a D0-stepping BCM2712.
    name = "broadcom/bcm2712-d-rpi-5-b.dtb";
    # The JMB585 on the Penta SATA HAT can only do 32-bit DMA (board_ahci_jmb585
    # in drivers/ata/ahci.c), but by default the Pi 5's PCIe has no inbound window
    # at 32-bit addresses. Without one the AHCI probe fails with ENOMEM and the
    # pool goes missing.
    #
    # dma-ranges and msi-parent are from the vendor `pcie-32bit-dma-pi5` overlay.
    # They map the bottom 2GiB of RAM at PCIe address 0 (buffers above that get
    # bounced via swiotlb), which leaves no window for MIP1, so MSIs go to the
    # controller's own MSI block. The 32-bit window in ranges and the clkreq mode
    # are from the vendor's base Pi 5 DT. Mainline's ranges would put BARs at the
    # same PCIe addresses as the DMA window.
    overlays = [
      {
        name = "pcie1-32bit-dma";
        dtsText = ''
          /dts-v1/;
          /plugin/;

          / {
            compatible = "brcm,bcm2712", "brcm,bcm2712-d0";

            fragment@0 {
              target = <&pcie1>;
              __overlay__ {
                #address-cells = <3>;
                #size-cells = <2>;
                brcm,clkreq-mode = "safe";
                msi-parent = <&pcie1>;
                ranges = <0x02000000 0x0 0x80000000 0x1b 0x80000000 0x0 0x80000000
                          0x43000000 0x4 0x00000000 0x18 0x00000000 0x3 0x00000000>;
                dma-ranges = <0x02000000 0x0 0x00000000 0x0 0x00000000 0x0 0x80000000>;
              };
            };
          };
        '';
      }
      # Not in the mainline DT until 7.4.
      {
        name = "cpu-thermal";
        dtsText = ''
          /dts-v1/;
          /plugin/;

          / {
            compatible = "brcm,bcm2712", "brcm,bcm2712-d0";

            fragment@0 {
              target = <&soc>;
              __overlay__ {
                #address-cells = <1>;
                #size-cells = <1>;

                avs-monitor@7d542000 {
                  compatible = "brcm,bcm2711-avs-monitor", "syscon", "simple-mfd";
                  reg = <0x7d542000 0xf00>;

                  thermal: thermal {
                    compatible = "brcm,bcm2711-thermal";
                    #thermal-sensor-cells = <0>;
                  };
                };
              };
            };

            fragment@1 {
              target-path = "/";
              __overlay__ {
                thermal-zones {
                  cpu-thermal {
                    polling-delay-passive = <1000>;
                    polling-delay = <1000>;
                    coefficients = <(-550) 450000>;
                    thermal-sensors = <&thermal>;

                    trips {
                      cpu-crit {
                        temperature = <110000>;
                        hysteresis = <0>;
                        type = "critical";
                      };
                    };
                  };
                };
              };
            };
          };
        '';
      }
    ];
  };
  # Overlays whose compatible doesn't match the DTB are silently skipped, which
  # here would mean booting without the pool.
  system.checks = [
    (pkgs.runCommand "norte-pcie1-32bit-dma" { nativeBuildInputs = [ pkgs.dtc ]; } ''
      dtb=${config.hardware.deviceTree.package}/${config.hardware.deviceTree.name}
      [ "$(fdtget -t x $dtb /axi/pcie@1000110000 ranges)" = "2000000 0 80000000 1b 80000000 0 80000000 43000000 4 0 18 0 3 0" ]
      [ "$(fdtget -t x $dtb /axi/pcie@1000110000 dma-ranges)" = "2000000 0 0 0 0 0 80000000" ]
      touch $out
    '')
  ];

  # The ZFS pool attached to this system was created before I installed NixOS,
  # using Ubuntu.
  # Following the suggestion of AI, I set mountpoint=legacy for each of the
  # datasets to stop zfs tools from auto-mounting them.
  boot.zfs.extraPools = [ "nas" ];
  fileSystems."/mnt/nas" = {
    device = "nas";
    fsType = "zfs";
    options = [ "nofail" ];
  };
  # /mnt/nas directly mounts the root dataset of the pool. In order to avoid
  # needing to snapshot this directory, the media tree is on a different
  # dataset. Snapshotting is disabled for that dataset vcia the
  # com.sun:auto-snapshot property on the dataset itself which I set
  # imperatively.
  fileSystems."/mnt/nas/media" = {
    device = "nas/media";
    fsType = "zfs";
    options = [ "nofail" ];
  };

  services.prometheus.exporters = {
    smartctl.enable = true;
    zfs.enable = true;
  };

  users.groups.media-writers = { };

  # Need media-writers ACL to support hardlinking with transmissions' output
  # (assuming protect_hardlinks=1)
  systemd.services.sonarr.serviceConfig.SupplementaryGroups = [
    config.users.groups.media-writers.name
  ];
  systemd.services.radarr.serviceConfig.SupplementaryGroups = [
    config.users.groups.media-writers.name
  ];

  systemd.tmpfiles.settings = {
    "10-mnt-nas-media" = {
      "/mnt/nas/media" = {
        z = {
          group = "media-writers";
          mode = "0775";
          user = "root";
        };
      };
      "/mnt/nas/media/transmission" = {
        Z = {
          group = "media-writers";
          mode = "0775";
          user = "root";
        };
      };
    };
  };

  # CIFS doesn't support file notifications so the Jellyfin watcher doesn't
  # notice new files. Crazy hack to fix it: Watch locally and trigger rescans
  # via the API :)
  # TODO: this is coupled with arr.nix, probably there should be an option to
  # report the directories to watch.
  age.secrets.jellarr-api-key.file = ../../secrets/jellarr-api-key.age;
  systemd.services.jellyfin-notifier = {
    description = "Watchexec Jellyfin API notifier";
    # I don't think depnding on a .mount unit like this is correct lmao
    after = [
      "network.target"
      "run-agenix.d.mount"
    ];
    unitConfig.RequiresMountsFor = [ "/mnt/nas/media" ];
    wantedBy = [ "multi-user.target" ];
    # Putting watchexec in here doesn't work since this PATH isn't used execute
    # the ExecStart, the ExecStart command is just executed with this PATH.
    path = [ pkgs.curl ];
    serviceConfig = {
      ExecStart =
        let
          jellyfinUrl =
            with homelab.servers.jellyfin;
            "http://${networking.hostName}:${builtins.toString bjackman.jellyfin.httpPort}";
          # watchexec prints the command it's running, which is useful, but it
          # risks leaking the API key into the journal. So put the actual key
          # read + update into its own little script.
          refreshScript = pkgs.writeShellScript "jellyin-refresh-library" ''
            set -eu -o pipefail
            key=$(cat ${config.age.secrets.jellarr-api-key.path})
            curl -f -X POST "${jellyfinUrl}/Library/Refresh?api_key=$key" -d "" 2>&1;
          '';
        in
        # --shell=none stops watchexec from trying to use a shell from $PATH,
        # since there isn't one in the service environment.
        "${pkgs.watchexec}/bin/watchexec --debounce 3s "
        + "--watch /mnt/nas/media/radarr --watch /mnt/nas/media/sonarr "
        + "--shell=none -- ${refreshScript}";
      Restart = "always";
      RestartSec = "5s";
    };
  };

  # norte has had at least 4.4G available, so this leaves its services over 1G.
  # The switch runs in a unit of its own, so this doesn't hold it back.
  systemd.services."slop-deploy@".serviceConfig = {
    MemoryHigh = "2500M";
    MemoryMax = "3G";
    MemorySwapMax = "1G";
    Nice = 10;
    IOSchedulingClass = "idle";
  };

  system.stateVersion = "25.11";
}
