{ system
, config
, pkgs
, inputs
, ...
}:
let
  username = "srcres";

  javaPkg = pkgs.javaPackages.compiler.temurin-bin.jdk-25;
  scalaPkg = pkgs.scala_3;
in
{
  imports = [
    ../options.nix

    ./newsboat.nix
    ./git.nix
    ./jujutsu.nix
    ./fish.nix
    ./gh.nix
    ./codex.nix
    ./neomutt.nix
    ./atuin.nix

    ./texlive
    ./yazi
    ./pi-coding-agent
    ./neovim
  ];

  home = {
    inherit username;
    homeDirectory = "/home/${username}";
  };
  home.sessionPath = [
    "~/.ghcup/bin"
  ];

  nixpkgs.config.allowUnfree = true;
  # nixpkgs.overlays = [
  #     (final: prev: {
  #         nur = {
  #             repos = {
  #                 srcres258 = import inputs.my-nur {
  #                     pkgs = final;
  #                 };
  #             };
  #         };
  #      })
  # ];

  home.packages = with pkgs; [
    cascadia-code

    nil
    lua-language-server
    pyright
    taplo
    marksman

    imagemagick
    tectonic
    ripgrep
    git-extras
    git-credential-outlook

    codespell

    mpv

    write-good
    ncdu
    hyperfine

    nodejs_24
    electron
    pnpm

    scons

    wireshark

    hexo-cli

    optnix
    nix-tree

    ffmpeg

    yt-dlp

    kubo

    hlint
    universal-ctags

    android-file-transfer

    unar

    jadx

    onefetch

    # thunderbird sets `meta.hydraPlatforms = [ ]`, so it is never substituted
    # from cache.nixos.org (on any platform) and always builds from source. On
    # an aarch64 SBC that single build dominates everything else in this
    # profile, so keep it on the x86 hosts only.
  ] ++ pkgs.lib.optionals (!pkgs.stdenv.hostPlatform.isAarch64) [
    thunderbird
  ] ++ [
    espeak

    # nixpkgs marks pandoc-crossref broken after a Hydra checkPhase
    # failure; markUnbroken restores the same derivation as the previous pin.
    (haskell.lib.markUnbroken haskellPackages.pandoc-crossref_0_3_25)

    mediainfo

    # Fonts
    lxgw-wenkai

    dmidecode

    img2pdf

    mkdocs

    typst

    graphviz

    minicom

    viu

    poppler-utils

    go-mtpfs

    inxi

    tldr

    ncdu

    mesa-demos
    radeontop

    # AMD ROCm tools are x86-only; rocm-smi has no aarch64 build.
  ] ++ pkgs.lib.optionals (!pkgs.stdenv.hostPlatform.isAarch64) [
    rocmPackages.rocm-smi
  ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
    # turbostat is built from the x86 kernel tree and is x86_64-only.
    linuxPackages.turbostat
  ] ++ [
    # Nix language
    nixd
    nixpkgs-fmt

    # Rust language
    cargo
    rustc
    rustfmt
    clippy
    rust-analyzer

    (
      let
        base = pkgs.appimageTools.defaultFhsEnvArgs;
      in
      pkgs.buildFHSEnv (base // {
        name = "fhs";
        targetPkgs = pkgs:
          (base.targetPkgs pkgs) ++ (with pkgs; [
            pkg-config
            ncurses
            SDL2
            file
            glibc.static

            # ... add more dependencies here ...
          ]);
        profile = "export FHS=1";
        runScript = "bash";
        extraOutputsToInstall = [ "dev" ];
      })
    )

    gdb

    # Go language
    gopls

    # Python language
    (python313.withPackages (ps: ((with ps; [
      numpy
      pandas
      matplotlib
      requests
      jupyter
      openai
      termcolor
      prompt-toolkit
      aprslib
      web3
      sphinx
      z3-solver
      distlib
      touying
    ]) ++ (config.my.python.packageGenerator ps))))
    yapf
    hatch

    # Lean language
    elan

    # Zig language
    zig
    zls
    lldb

    # Rocq language
    (rocq-core.withPackages (ps: [
      ps.stdlib
    ]))
  ] ++ (with nur.repos.srcres258; [
    jyyslide-util
    adif-manage
    bibox
    sootty
    waveql
    docx-cli
  ]) ++ [ javaPkg scalaPkg ];
  home.sessionVariables = {
    EDITOR = "nvim";
    VISUAL = "nvim";

    RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
  };
  xdg.enable = true;
  xdg.cacheHome = builtins.toPath "/home/${config.home.username}/.cache";

  programs.fzf.enable = true;

  programs.pgcli.enable = true;

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  programs.go.enable = true;

  programs.pandoc.enable = true;

  programs.fastfetch = {
    enable = true;
    settings =
      let
        logoFile = ./furry.lgo;
      in
      {
        modules = [
          "title"
          "separator"
          "os"
          "host"
          "kernel"
          "uptime"
          "packages"
          "shell"
          "display"
          "de"
          "wm"
          "wmtheme"
          "theme"
          "icons"
          "font"
          "cursor"
          "terminal"
          "terminalfont"
          "cpu"
          "gpu"
          "memory"
          "swap"
          "disk"
          "localip"
          "battery"
          "poweradapter"
          "locale"
          "break"
          "colors"
        ];
        logo = {
          type = "auto"; # Logo type: auto, builtin, small, file, etc.
          source = "${logoFile}"; # Built-in logo name or file path
          width = 35; # Width in characters (for image logos)
          height = 35; # Height in characters (for image logos)
          padding = {
            top = 0; # Top padding
            left = 0; # Left padding
            right = 2; # Right padding
          };
          color = {
            # Override logo colors
            "1" = "blue";
            "2" = "green";
          };
        };
      };
  };

  programs.poetry.enable = true;

  programs.password-store = {
    enable = true;
    settings = {
      PASSWORD_STORE_DIR = "$XDG_DATA_HOME/password-store";
    };
  };

  programs.gpg.enable = true;

  services.gpg-agent = {
    enable = true;
    enableSshSupport = true;
    pinentry.package = pkgs.pinentry-tty;
  };

  fonts.fontconfig = {
    enable = true;
    defaultFonts = {
      emoji = [ "Noto Color Emoji" ];
      monospace = [
        "Noto Sans Mono CJK SC"
        "Sarasa Mono SC"
        "DejaVu Sans Mono"
      ];
      sansSerif = [
        "Noto Sans CJK SC"
        "Source Han Sans SC"
        "DejaVu Sans"
      ];
      serif = [
        "Noto Serif CJK SC"
        "Source Han Serif SC"
        "DejaVu Serif"
      ];
    };
  };

  programs.fd.enable = true;

  programs.eza.enable = true;

  programs.bat = {
    enable = true;
    config = {
      # "ansi" follows the terminal palette, so bat matches the fish colours
      # instead of shipping its own baked-in theme.
      theme = "ansi";
      style = "numbers,changes,header,grid";
      pager = "less -FR";
    };
  };

  # `z` / `zi` / `zoxide` are fish functions created by `zoxide init fish`; the
  # Home Manager module wires that up automatically via the fish integration.
  programs.zoxide.enable = true;
}

