{
  inputs,
  commonArgs,
  system,
  self,
  ...
}:
let
  mkHalcyon =
    {
      name,
      nixpkgs ? inputs.nixpkgs,
      extraModules ? [ ],
    }:
    nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        ./_hardware-configuration.nix
        self.nixosModules.halcyon
      ] ++ extraModules;

      specialArgs = commonArgs // {
        host = name;
      };
    };
in
{
  flake.nixosConfigurations = {
    halcyon = mkHalcyon {
      name = "halcyon";
    };

    halcyon-plasma-beta = mkHalcyon {
      name = "halcyon-plasma-beta";
      nixpkgs = inputs.nixpkgs-plasma-beta;
      extraModules = [
        (
          { lib, ... }:
          {
            services.displayManager = {
              sddm.enable = lib.mkForce false;
              plasma-login-manager.enable = true;
            };

            system.nixos.tags = [ "plasma-67" ];
            system.stateVersion = inputs.nixpkgs.lib.mkDefault "25.11";
          }
        )
      ];
    };
  };

  flake.nixosModules.halcyon =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.apps
        self.nixosModules.core
        self.nixosModules.desktop-environments
        self.nixosModules.nix
      ];

      # Extra disk-backed capacity for concurrent builds; keep zram preferred.
      swapDevices = [
        {
          device = "/swapfile";
          size = 64 * 1024; # MiB (64 GiB)
          priority = 1;
        }
      ];

      nixos = {
        # hardware.bluetooth = {
        #   enable = true;
        #   powerOnBoot = true;
        # };

        performance = {
          kernel = "performance";
        };
      };

      # Encode on the RX 7900 XTX (renderD129 is the integrated GPU).
      services.helios.settings.adapter_name = "/dev/dri/renderD128";

      # Second NVMe (NE-512, 476.9 GB): scratch for Jet dev build artifacts.
      # nofail: the system still boots if the drive is missing or unformatted.
      fileSystems."/mnt/jetscratch" = {
        device = "/dev/disk/by-label/jetscratch";
        fsType = "ext4";
        options = [
          "noatime"
          "nofail"
          "x-systemd.device-timeout=5s"
        ];
      };
      systemd.tmpfiles.rules = [
        "d /mnt/jetscratch 0755 nate users -"
        # Only programs that ask for huge pages may make the kernel look for
        # them. With "defer+madvise" kswapd emptied memory without end (about
        # 340 MB/s, 36 GB swapped out) while 43 GB was free (2026-12-23).
        "w /sys/kernel/mm/transparent_hugepage/defrag - - - - madvise"
      ];
      # Jet dev: off-drive cargo targets, candidates and scratch (Tools/agent/jet-env).
      environment.variables.JET_SCRATCH_ROOT = "/mnt/jetscratch";

      # The scratch NVMe is a DRAM-less drive that Jet agents fill and empty
      # every day. Untrimmed, its writes fell to 5-25 MB/s and a write backlog
      # froze the whole desktop (2026-11-11). Trim every filesystem daily, and
      # trim the scratch drive on its own timer as well, so it is never skipped.
      services.fstrim.interval = "daily";
      systemd.services.jetscratch-fstrim = {
        description = "Trim the Jet scratch drive";
        unitConfig.RequiresMountsFor = "/mnt/jetscratch";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.util-linux}/bin/fstrim --verbose /mnt/jetscratch";
          IOSchedulingClass = "idle";
        };
      };
      systemd.timers.jetscratch-fstrim = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "*-*-* 00/6:30:00";
          Persistent = true;
          RandomizedDelaySec = "10min";
        };
      };

      # Cap unwritten data so one slow disk can never stall every program:
      # writers are throttled at 1 GiB of dirty pages instead of about 12 GiB
      # (20% of RAM), and background writeback starts at 256 MiB.
      boot.kernel.sysctl = {
        "vm.dirty_bytes" = 1024 * 1024 * 1024;
        "vm.dirty_background_bytes" = 256 * 1024 * 1024;
      };

      # A crashing compiler that reserves terabytes of address space wrote
      # dumps of tens of GB each (2026-12-23). Keep dumps small and few.
      systemd.coredump.settings.Coredump = {
        ProcessSizeMax = "1G";
        ExternalSizeMax = "1G";
        MaxUse = "2G";
      };
    };
}
