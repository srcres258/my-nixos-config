{ pkgs
, lib
, config
, inputs
, ...
}:
let
  javaPkg = pkgs.javaPackages.compiler.temurin-bin.jdk-25;
in
{
  imports = [
    ./vscode.nix
    ./niri.nix
    ./river.nix
    ./zen-editor.nix
    ./libnfc.nix

    ./wl-kbptr
  ];

  home.packages = with pkgs; [
    wechat

    drawio

    feishu

    tor-browser

    rkdeveloptool

    gtkwave

    qemu

    whisper-cpp
    spek
    fcrackzip

    libreoffice

    wf-recorder

    # Screenshot tools
    grim
    slurp
    satty

    # Scala language
    scala-cli
    sbt
    inputs.mill-legacy-nixpkgs.legacyPackages.${system}.mill
    ammonite
    scalafmt
    scalafix
    metals
    bloop

    # Verilog / SystemVerilog language
    verible
  ];

  home.sessionVariables = {
    JAVA_HOME = "${javaPkg}";
    COURSIER_CACHE = "${config.xdg.cacheHome}/coursier";
    SBT_OPTS = "-Dsbt.ivy.home=${config.xdg.cacheHome}/ivy2 -Dsbt.global.base=${config.xdg.configHome}/sbt -Dsbt.coursier.home=${config.xdg.cacheHome}/coursier";
  };

  programs.bluetuith.enable = true;

  # Pi suspends its TUI while GnuPG's own pinentry asks for the passphrase.
  # Keep the password out of Pi and show the prompt in the terminal instead.
  services.gpg-agent.pinentry.package = lib.mkForce pkgs.pinentry-curses;
}
