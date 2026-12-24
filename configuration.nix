{ inputs
, config
, lib
, pkgs
, pkgs-unstable
, ...
}: {
  nix.gc.automatic = false;

  networking.networkmanager.enable = true;
  # Open some ports for testing purposes.
  networking.firewall = {
    allowedTCPPorts = [ 11451 ];
  };
  # Add extra hosts.
  networking.extraHosts = ''
    185.199.108.133 raw.githubusercontent.com
    2606:50c0:8000::154 raw.githubusercontent.com
  '';

  # Set your time zone.
  time.timeZone = "Asia/Shanghai";
  # Treat the hardware clock as UTC.
  time.hardwareClockInLocalTime = false;

  # Configure network proxy if necessary
  # networking.proxy.default = "http://user:password@proxy:port/";
  # networking.proxy.noProxy = "127.0.0.1,localhost,internal.domain";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";
  # console = {
  #   font = "Lat2-Terminus16";
  #   keyMap = "us";
  #   useXkbConfig = true; # use xkb.options in tty.
  # };

  # Enable the X11 windowing system.
  # services.xserver.enable = true;

  # Configure keymap in X11
  # services.xserver.xkb.layout = "us";
  # services.xserver.xkb.options = "eurosign:e,caps:escape";

  # Enable CUPS to print documents.
  # services.printing.enable = true;

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.users.srcres = {
    # Read at activation time (not evaluation time), so the hash never enters
    # the Nix store and the system closure stays bit-for-bit reproducible. If
    # the file is absent, activation only warns and the account keeps whatever
    # password it already had; create it once with:
    #
    #   sudo install -d -m 0700 /var/lib/nixos/secrets
    #   mkpasswd -m yescrypt | sudo tee /var/lib/nixos/secrets/srcres.passwd
    hashedPasswordFile = "/var/lib/nixos/secrets/srcres.passwd";
    isNormalUser = true;
    description = "src_resources";
    extraGroups = [
      "wheel" # Enable 'sudo' for the user.
      "networkmanager"
      "audio"
      "video" # Grant access to /dev/dri/card* DRM devices
      "render" # Grant access to /dev/dri/renderD* render nodes
      "docker"
      "wireshark"
      "i2c"
      "input" # Grant access to /dev/input devices
    ];
    shell = pkgs.fish;
  };

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # List packages installed in system profile.
  # You can use https://search.nixos.org/ to find more packages (and options).
  environment.systemPackages = (with pkgs; ([
    home-manager

    # Use Niri as the desktop environment.
    xwayland-satellite

    vim # Do not forget to add an editor to edit configuration.nix! The Nano editor is also installed by default.
    wget
    git

    tree
    pstree

    zip
    xz
    unzip
    p7zip

    socat
  ] ++ lib.optionals (!pkgs.stdenv.hostPlatform.isAarch64) [
    rar
    unrar
  ] ++ [
    cowsay
    file
    which
    tree
    gnused
    gnutar
    gawk
    zstd
    gnupg

    btop

    strace
    ltrace
    lsof

    sysstat
    lm_sensors
    ethtool
    pciutils
    usb-modeswitch
    usbutils

    wireplumber
    brightnessctl

    mesa
  ] ++ lib.optionals (!pkgs.stdenv.hostPlatform.isAarch64) [
    amdgpu_top
  ] ++ [
    python313

    bluez-experimental

    gcc
    gnumake
    ccache
    ddcutil

    libmtp

    dig

    jq

    nix-output-monitor
    nix-prefetch-git

    prefetch-npm-deps

    killall

    pv

    net-tools

    openssl

    inetutils
    nftables
    iptables
    tcpdump

    cachix

    parted
    e2fsprogs
    util-linux

    # man pages
    man-pages
    man-pages-posix

    dust
  ]) ++ (with pkgs-unstable; [
    nix-sweep
  ]));

  environment.variables.EDITOR = "vim";

  environment.extraSetup = ''
    find "$out/share/man" \
        -mindepth 1 -maxdepth 1 \
        -not -name "man[1-8]" \
        -exec rm -r "{}" ";"

    rm -r "$out/share/man/man3"
  '';

  programs.fish = {
    enable = true;

    interactiveShellInit = ''
      fish_vi_key_bindings insert

      set fish_cursor_default     block      blink
      set fish_cursor_insert      line       blink
      set fish_cursor_replace_one underscore blink
      set fish_cursor_visual      block
    '';
  };

  programs.niri.enable = true;

  programs.java = {
    enable = true;
    package = pkgs.jetbrains.jdk; # Use Jetbrains' JDK by default.
  };

  programs.tmux.enable = true;

  programs.ccache.enable = true;

  # Some programs need SUID wrappers, can be configured further or are
  # started in user sessions.
  # programs.mtr.enable = true;
  # programs.gnupg.agent = {
  #   enable = true;
  #   enableSSHSupport = true;
  # };

  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
    pinentryPackage = pkgs.pinentry-tty;
  };

  programs.nix-ld.enable = true;

  programs.nh.enable = true;

  # List services that you want to enable:

  fonts = {
    packages = with pkgs; [
      adwaita-fonts

      noto-fonts-color-emoji
      nerd-fonts.symbols-only

      noto-fonts-cjk-sans
      noto-fonts-cjk-serif

      source-code-pro
      hack-font
      jetbrains-mono
      maple-mono.variable

      terminus_font

      cascadia-code
    ];
    fontDir.enable = true;
  };

  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;

  # Copy the NixOS configuration file and link it from the resulting system
  # (/run/current-system/configuration.nix). This is useful in case you
  # accidentally delete configuration.nix.
  # system.copySystemConfiguration = true;

  services.flatpak.enable = true;

  # Define the responses to system key events.
  services.logind.settings.Login = {
    HandlePowerKey = "ignore";
    HandleRebootKey = "ignore";
    HandleSuspendKey = "ignore";
    HandleHibernateKey = "ignore";
    HandleLidSwitch = "ignore";
    HandleLidSwitchDocked = "ignore";
  };

  # Enable i2c hardware.
  hardware.i2c.enable = true;

  # Wayland WM 没有 Display Manager 时确保 XDG autostart 生效
  services.xserver.desktopManager.runXdgAutostartIfNone = true;

  # Remove nix-channel related tools & configs, we use flakes instead.
  nix.channel.enable = false;

  nix.settings.substituters = [
    "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store"
    "https://mirrors.ustc.edu.cn/nix-channels/store"
    #"https://mirror.sjtu.edu.cn/nix-channels/store"
  ];

  # Allow local Nix builds to reuse the persistent compiler cache. The target
  # Raspberry Pi configuration declares the same path for native board builds.
  nix.settings.extra-sandbox-paths = [ "/var/cache/ccache" ];

  # Cachix: yazi, nur-packages-srcres258, and the CI-built aarch64 cache.
  # Drop the last entry from both lists if the cache is ever deleted.
  nix.settings.extra-substituters = [
    "https://yazi.cachix.org"
    "https://nur-packages-srcres258.cachix.org"
    "https://srcres-nixos-config.cachix.org"
  ];
  nix.settings.extra-trusted-public-keys = [
    "yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k="
    "nur-packages-srcres258.cachix.org-1:3Nn/bNoV5HnI1RoN5uOtkHrPq078veIhjJZmF0FUGP0="
    "srcres-nixos-config.cachix.org-1:BOlbM7cuGZ1trhfpJ3Yhtr1jHff1hIkM8NUhvqK/ISg="
  ];

  nix.settings.trusted-users = [
    "root"
    "srcres"
  ];

  # Enable man pages.
  documentation.man.enable = true;

  # Vulnerability fix: in preventing of the Dirty Frag
  # kernel vulnerability.
  boot.blacklistedKernelModules = [ "esp4" "esp6" "rxrpc" ];
  boot.extraModprobeConfig = ''
    install esp4 ${pkgs.coreutils}/bin/false
    install esp6 ${pkgs.coreutils}/bin/false
    install rxrpc ${pkgs.coreutils}/bin/false
  '';
  boot.kernel.sysctl."kernel.yama.ptrace_scope" = 2;

  # Settings for systemd --user, written to /etc/systemd/user.conf.
  systemd.user.settings.Manager.DefaultTimeoutStopSec = "30s";
}

