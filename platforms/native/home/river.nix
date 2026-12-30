{ pkgs
, config
, lib
, ...
}:

let
  localBinScripts = [
    "audio"
    "bright"
    "wiki"
    "heart"
    "books"
    "blue"
    "speaker"
    "emoji"
    "jdoc"
    "wttr"
    "dcal"
    "lsmus"
    "clip"
    "damblocks"
    "exiland"
    "hibe"
    "wmenu-run-color"
    "mag"
    "shoot"
    "address"
    "wsk"
    "colors.sh"
    "wmenu-color"
    "scope"
    "numlock-on"
  ];
in
{
  home.packages = with pkgs; [
    # niri-style entrypoints
    kitty
    wofi
    kdePackages.dolphin
    wlrctl
    wtype
    ydotool

    # unixchad / kwm script deps
    foot
    wmenu
    fzf
    dmenu
    waylock
    wshowkeys
    firejail
    libnotify
    psmisc
    wireplumber
    pulseaudio
    bluez
    curl
    util-linux
    w3m
    grim
    slurp
    wlr-randr
    swayimg
    maim
    slop
    xrandr
    nsxiv
    cliphist
    xsel
    wob
    xob
    mpd
    mpc
    zathura
    zathuraPkgs.zathura_pdf_mupdf
  ];

  wayland.windowManager.river = {
    enable = true;

    # 很重要：显式使用新版 river，而不是 HM 默认的 river-classic
    package = pkgs.river;

    settings = {
      # 只放 compositor 相关
    };

    extraConfig = ''
      PATH="${lib.makeBinPath [ pkgs.ydotool ]}:$PATH" ${config.home.homeDirectory}/.local/bin/numlock-on &

      i=0
      while [ "$i" -lt 50 ] && [ ! -p "''${XDG_RUNTIME_DIR}/damblocks.fifo" ]; do
        i=$((i + 1))
        sleep 0.1
      done

      ${pkgs.nur.repos.srcres258.kwm}/bin/kwm &
    '';
  };

  systemd.user.services.damblocks = {
    Unit = {
      Description = "kwm status bar daemon";
      PartOf = [ "river-session.target" ];
    };

    Service = {
      ExecStart = "${config.home.homeDirectory}/.local/bin/damblocks --fifo";
      Restart = "on-failure";
      RestartSec = 1;
      Environment = [
        "PATH=${lib.makeBinPath (with pkgs; [
          bash
          coreutils
          gawk
          gnused
          procps
        ])}"
      ];
    };

    Install = {
      WantedBy = [ "river-session.target" ];
    };
  };

  systemd.user.services.ydotoold = {
    Unit = {
      Description = "ydotool daemon";
    };

    Service = {
      ExecStart = "${pkgs.ydotool}/bin/ydotoold --socket-path=%t/.ydotool_socket --socket-perm=0600";
      Restart = "on-failure";
    };

    Install = {
      WantedBy = [ "default.target" ];
    };
  };

  xdg.configFile."kwm/config.zon".source = ./config.zon;

  home.file = builtins.listToAttrs (map
    (name: {
      name = ".local/bin/${name}";
      value = {
        source = ./scripts/${name};
        executable = true;
      };
    })
    localBinScripts);
}
