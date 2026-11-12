{
  writeHaskellBinWrapped,
  mkOpSecret,
  opnixSecretsDir,
  ...
}:
let
  ghTokenPath = "${opnixSecretsDir}/ghToken";
in
{
  _module.args.ghTokenPath = ghTokenPath;

  flake.modules.nixos.ai-agents = {
    systemd.user.slices.ai-agents = {
      description = "Resource slice for AI agent sessions";
      sliceConfig = {
        CPUAccounting = true;
        CPUQuota = "1000%";
        CPUWeight = 50;
        IOWeight = 50;
        # Fork-bomb backstop; counts threads, so parallel builds need headroom.
        TasksMax = 8192;
      };
    };

    # agent-jail binds a session dir from here over the jail's /tmp, and a
    # bind inherits nix-mineral's noexec on /var/tmp. Sticky mode so users
    # can create their own session dirs, as under /var/tmp itself.
    fileSystems."/var/tmp/agents" = {
      device = "/var/tmp/agents";
      fsType = "none";
      options = [
        "bind"
        "exec"
        "nosuid"
        "nodev"
      ];
    };
    systemd.tmpfiles.rules = [ "d /var/tmp/agents 1777 root root -" ];

    # The jail holds the caller's pty without --new-session; TIOCSTI would
    # let it type into the host shell.
    boot.kernel.sysctl."dev.tty.legacy_tiocsti" = 0;

    services.onepassword-secrets.secrets.ghToken = mkOpSecret {
      service = "github-rwzfs";
      field = "token";
      owner = "hcentner";
      services = [ ];
    };
  };
  flake.modules.homeManager.ai-agents =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      agent-jail = writeHaskellBinWrapped pkgs "agent-jail" {
        libraries = with pkgs.haskellPackages; [
          turtle
          directory
          unix
          text
        ];
      } (builtins.readFile ./agent-jail.hs);
    in
    {
      home.packages = [
        agent-jail
        pkgs.cloud-hypervisor
      ];

      # Go's read-only module cache in session state breaks sbox's rm -rf prune
      home.activation.goModCache = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p ${config.home.homeDirectory}/go/pkg/mod
      '';

      programs.sbox = {
        enable = true;
        network = "isolated";
        shareHistory = "off";
        shareKnownHosts = false;
        allowAudio = false;
        bind = {
          "$HOME/.cache/cargo-target" = { };
          "$HOME/.cache/sccache" = { };
          "$HOME/go/pkg/mod" = { };
          "$HOME/.infisical" = { };
          "$HOME/.local/share/nix" = { };
          "$HOME/.local/share/gh" = { };
        };
        bindReadOnly = {
          # config.yml names pager/editor commands the host gh would run.
          "$HOME/.config/gh" = { };
          "$HOME/.cargo/config.toml" = { };
          # home-manager puts gh extensions here, not under .config/gh.
          "$HOME/.local/share/gh" = { };
        };
      };
    };
}
