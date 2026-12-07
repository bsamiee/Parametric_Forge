{
  host,
  pkgs,
  ...
}:
{
  home.packages = [ pkgs.openssh ];
  xdg.configFile."ssh/id_ed25519.pub".text = host.ssh.publicKey + "\n";
}
