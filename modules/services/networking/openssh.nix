{
  flake.modules.nixos.openssh = _: {
    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = true;
        PermitRootLogin = "no";
      };
    };

    networking.firewall.allowedTCPPorts = [ 22 ];

    ephemeralRoot.persist.directories = [
      "/etc/ssh"
    ];
  };
}
