# Minimal NixOS configuration for a Raspberry Pi 4 Model B.
#
# Unlike every other host in this repository, srcres-rpi does not load the
# shared ./configuration.nix base: that base carries a full desktop stack
# (niri, flatpak, large package/font sets) which this board does not need.
# Everything required to boot and administer the machine lives here.
{ lib
, pkgs
, inputs
, ...
}: {
  imports = [
    # nixpkgs' aarch64 SD-image builder: creates the FAT /boot/firmware
    # partition plus the ext4 root layout that the U-Boot chainload below
    # expects. Build with:
    #   nix build .#nixosConfigurations.srcres-rpi.config.system.build.sdImage
    "${inputs.nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"

    # Live audio relay (upstream HLS -> Ogg Opus) plus the local Icecast sink.
    # Currently disabled: the module is kept for reference, but importing it
    # enables audiorelay, the hand-written icecast service and opens TCP 8000.
    # ./audiorelay.nix
  ];

  # The Raspberry Pi GPU firmware cannot read extlinux.conf, so stage the
  # firmware partition and chainload U-Boot, which then boots the NixOS
  # generations listed in extlinux.conf.
  hardware.raspberry-pi.firmware = {
    # Repopulate /boot/firmware on every switch so kernel/firmware updates
    # actually reach the SD card.
    enable = true;
    uboot.enable = true;
  };

  # sd-image-aarch64.nix mounts the firmware partition with `noauto`, so it is
  # never mounted at boot and the firmware activation script above would skip
  # itself every time. Mount it (still `nofail`, so a bad card cannot block
  # boot) and stop tracking access times on the FAT partition too.
  fileSystems."/boot/firmware".options = lib.mkForce [ "nofail" "noatime" ];

  # The sd-image default of 30 MiB (nixos/modules/installer/sd-card/
  # sd-image.nix) dates from when the firmware partition held ~18 MiB. The
  # nixos-hardware installer above stages the whole vendor set instead: 8
  # start*.elf (~22 MB), 28 device trees, 356 overlays and u-boot.bin, i.e.
  # ~25.5 MB, and it writes each file through a `cp` to `<name>.tmp` plus a
  # rename, so the peak demand is that plus the largest single file
  # (start_db.elf, 4.8 MB). A 30 MiB partition leaves ~5 MiB free and fails
  # with ENOSPC on a live switch. 100 MiB costs nothing on a 64 GiB card and
  # leaves room for the firmware set to grow.
  #
  # NOTE: this only sizes the partition when the image is built and flashed.
  # The root partition is grown to fill the card on first boot, so a partition
  # table that already has 30 MiB here cannot be enlarged in place.
  sdImage.firmwareSize = 100;

  hardware.enableRedistributableFirmware = true;

  # NixOS enables zfs by default, which would build a zfs kernel module against
  # the vendor kernel for no benefit here: root is ext4 and /boot/firmware is
  # vfat.
  boot.supportedFilesystems.zfs = lib.mkForce false;

  # The nixos-hardware raspberry-pi-4 profile selects a vendor `linux-rpi`
  # kernel built from source, so it is generally not in a binary cache.
  # Uncomment the next line to fall back to the mainline kernel instead.
  # boot.kernelPackages = pkgs.linuxPackages_latest;

  # Linux 7.3 added the __u128 definition required by glibc 2.44's arm64 UAPI
  # headers, but the Raspberry Pi 6.18 vendor kernel's BPF tools lack it.
  # Backport Nixpkgs #581990 until it reaches the 26.11 stable channel or the
  # vendor kernel is updated to 7.3 or later. nixos-hardware's kernel
  # definition replaces a passed kernelPatches argument, so extend the package
  # set it uses and let its existing conditional include the backport.
  boot.kernelPackages =
    let
      rpiPkgs = pkgs.extend (_: prev: {
        kernelPatches = prev.kernelPatches // {
          tools_128bit_types = {
            name = "tools-add-128-bit-integer-types-for-aarch64";
            patch = prev.fetchpatch {
              url = "https://github.com/torvalds/linux/commit/10a47fb67340bca274276faf855d7d460afd9a7a.patch";
              hash = "sha256-w6ZnvodW2kS3bqtZVvVN5qDt1Zc7fJvnywki3MBsER0=";
            };
          };
        };
      });
    in
    lib.mkForce (
      rpiPkgs.linuxPackagesFor (
        rpiPkgs.callPackage "${inputs.nixos-hardware}/raspberry-pi/common/kernel.nix" {
          rpiVersion = 4;
          # This kernel is instantiated directly rather than as a top-level
          # package, so programs.ccache.packageNames cannot select it. Use the
          # official ccache stdenv explicitly for this derivation instead.
          stdenv = rpiPkgs.ccacheStdenv.override {
            extraConfig = ''
              export CCACHE_COMPRESS=1
              export CCACHE_SLOPPINESS=random_seed
              export CCACHE_DIR=/var/cache/ccache
              export CCACHE_UMASK=007
              if [ ! -d "$CCACHE_DIR" ]; then
                echo "ccache directory '$CCACHE_DIR' does not exist" >&2
                exit 1
              fi
              if [ ! -w "$CCACHE_DIR" ]; then
                echo "ccache directory '$CCACHE_DIR' is not writable" >&2
                exit 1
              fi
            '';
          };
        }
      )
    );

  # boot.initrd.includeDefaultModules pulls in
  # nixos/modules/hardware/all-hardware.nix, which names a broad set of
  # modules that the vendor `linux-rpi` config does not build. The initrd
  # module closure aborts on the first unresolvable name:
  #
  #   modprobe: FATAL: Module dw-hdmi not found in directory .../6.18.50
  #
  # Everything below is absent from Linux 6.18.50 on this board and belongs to
  # other SoCs (Rockchip, Allwinner), FireWire (ohci1394, sbp2) or ancient
  # parallel ATA. Dropping them individually keeps the build-time check alive
  # for modules that are genuinely missing, which is why
  # boot.initrd.allowMissingModules is deliberately not used here.
  boot.initrd.availableKernelModules = lib.genAttrs [
    "dw-hdmi"
    "dw-mipi-dsi"
    "ohci1394"
    "pata_qdi"
    "pata_winbond"
    "pcie-rockchip-host"
    "phy-rockchip-pcie"
    "pwm-sun4i"
    "rockchip-rga"
    "rockchipdrm"
    "sbp2"
    "sun4i-drm"
    "sun8i-mixer"
  ]
    (_: lib.mkForce false);

  # --------------------------------------------------------------------------
  # SD card write reduction
  #
  # The system disk is the TF card, so everything below either keeps writes in
  # RAM or batches them. Nothing here makes the root filesystem volatile:
  # /nix, /home, /etc, /var/lib and friends stay on the ext4 partition and
  # survive reboots. See AGENTS.md before adding a tmpfs root / impermanence.
  # --------------------------------------------------------------------------

  # Stop updating access times on every read of the root filesystem.
  # List options are merged, so the sd-image device/fsType stay intact.
  fileSystems."/".options = [ "noatime" ];

  # /tmp lives in RAM. tmpfsSize is an upper bound, not a reservation, so an
  # idle system does not lose 2 GiB of the 8 GiB to it.
  boot.tmp = {
    useTmpfs = true;
    tmpfsSize = "25%";
  };

  # Keep the journal in /run (tmpfs) instead of /var/log so log traffic never
  # reaches the card. Trade-off: logs from before a reboot are gone, which also
  # means a crash that needs post-mortem debugging leaves no trace. Set
  # `Storage = "persistent"` if that matters more than card wear.
  services.journald.settings.Journal = {
    Storage = "volatile";
    RuntimeMaxUse = "64M";
    RuntimeMaxFileSize = "8M";
  };

  # No on-disk swap; compress spare pages into a zram device instead. 25% of
  # 8 GiB is the logical swap size, again not a reservation. lz4 keeps the
  # CPU cost low on the Pi 4; the zstd default compresses better.
  swapDevices = [ ];
  zramSwap = {
    enable = true;
    memoryPercent = 25;
    algorithm = "lz4";
  };

  # Core dumps would be one-off large writes to the card.
  systemd.coredump.enable = false;

  # The extlinux builder copies every generation's kernel and initrd into
  # /boot/nixos on the root filesystem. Keep 5 generations instead of the
  # default 20 so stale copies do not pile up on the card (rollback still works
  # within those 5).
  boot.loader.generic-extlinux-compatible.configurationLimit = 5;

  # Batch dirty-page writeback instead of flushing every 5s/30s. This trades
  # up to ~2 minutes of unflushed data on a power cut for far fewer small
  # writes. Both values are centiseconds.
  boot.kernel.sysctl = {
    "vm.dirty_writeback_centisecs" = 6000;
    "vm.dirty_expire_centisecs" = 12000;
  };

  networking = {
    hostName = "srcres-rpi";
    networkmanager.enable = true;
    firewall = {
      enable = true;
      # ddns-go web UI/API; the service binds 0.0.0.0:9876.
      allowedTCPPorts = [ 9876 ];
    };
  };

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = true;
    openFirewall = true;
  };

  users.users.srcres = {
    # See ./configuration.nix: the hash is read at activation time so the
    # closure stays reproducible. On a freshly flashed card there is no file
    # yet, so log in on the serial console / attached keyboard and run
    # `passwd` once, or drop the file into /var/lib/nixos/secrets first.
    hashedPasswordFile = "/var/lib/nixos/secrets/srcres.passwd";
    isNormalUser = true;
    description = "src_resources";
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    shell = pkgs.fish;
  };

  programs.fish.enable = true;

  # The shared base (./configuration.nix) enables this; this host does not load
  # it, so the same option has to be repeated here.
  programs.nh.enable = true;

  environment.systemPackages = with pkgs; [
    # Editors and shell basics.
    vim
    git
    wget
    tmux
    tree

    # Diagnostics and archives.
    file
    unzip
    htop
    pciutils
    usbutils
    lm_sensors

    home-manager
  ];

  # Set your time zone.
  time.timeZone = "Asia/Shanghai";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  # Remove nix-channel related tools & configs, we use flakes instead.
  nix.channel.enable = false;

  # Keep compiler results across interrupted local kernel builds. The cache is
  # outside the Nix store and is mounted into build sandboxes below.
  programs.ccache = {
    enable = true;
    cacheDir = "/var/cache/ccache";
  };

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    trusted-users = [
      "root"
      "srcres"
    ];
    extra-sandbox-paths = [ "/var/cache/ccache" ];
    substituters = [
      "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store"
      "https://mirrors.ustc.edu.cn/nix-channels/store"
    ];
    # Cachix: yazi, nur-packages-srcres258, and the CI-built aarch64 cache.
    # Drop the last entry from both lists if the cache is ever deleted.
    extra-substituters = [
      "https://yazi.cachix.org"
      "https://nur-packages-srcres258.cachix.org"
      "https://srcres-nixos-config.cachix.org"
    ];
    extra-trusted-public-keys = [
      "yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k="
      "nur-packages-srcres258.cachix.org-1:3Nn/bNoV5HnI1RoN5uOtkHrPq078veIhjJZmF0FUGP0="
      "srcres-nixos-config.cachix.org-1:BOlbM7cuGZ1trhfpJ3Yhtr1jHff1hIkM8NUhvqK/ISg="
    ];
  };

  # DDNS config
  systemd.services.ddns-go = {
    description = "ddns-go Dynamic DNS Client";

    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];

    serviceConfig = {
      Type = "simple";

      ExecStart = ''
        ${pkgs.ddns-go}/bin/ddns-go \
          -l 0.0.0.0:9876 \
          -f 300 \
          -c /var/lib/ddns-go/config.yaml
      '';

      Restart = "on-failure";
      RestartSec = "10s";
    };
  };

  # This option defines the first version of NixOS installed on this host.
  system.stateVersion = "26.05";
}
