{ lib, ... }: {
  # Lanzaboote takes over systemd-boot installation and signs boot artifacts.
  boot.loader.systemd-boot.enable = lib.mkForce false;

  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
  };
}
