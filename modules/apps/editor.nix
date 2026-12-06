{
  mkCompletionAlias,
  ghTokenPath,
  wrapHaskellScript,
  ...
}:
{
  haskellScripts.agent-ls = {
    src = ./agent-ls.hs;
    libraries =
      hp: with hp; [
        aeson
        bytestring
        directory
        filepath
        text
        time
      ];
  };

  flake.modules.homeManager.editor =
    {
      pkgs,
      lib,
      claude-code,
      ...
    }:
    let
      # sbox does not clear the environment, so GH_TOKEN exported here is
      # inherited by the agent inside the sandbox. The token lives on tmpfs,
      # so it is absent until opnix-secrets.service has run.
      loadGhToken = ''
        if [ -r ${ghTokenPath} ]; then
          GH_TOKEN="$(cat ${ghTokenPath})"
          export GH_TOKEN
        else
          echo "warning: opnix secrets unavailable (${ghTokenPath}); GH_TOKEN unset" >&2
        fi
      '';
      agent-ls = wrapHaskellScript pkgs "agent-ls" { };
      # bwrap refuses a missing bind source, so state is seeded on the host.
      mkJail =
        {
          name,
          dirs ? [ ],
          files ? [ ],
          sessions ? null,
          command,
        }:
        let
          writeable = lib.concatMapStringsSep " " (p: ''--writeable "$HOME/${p}"'') (dirs ++ files);
        in
        mkCompletionAlias pkgs "agent-jail" (
          pkgs.writeShellApplication {
            inherit name;
            text = ''
              ${lib.optionalString (sessions != null) ''
                if [ "''${1-}" = ls ]; then
                  shift
                  exec -a "${name} ls" ${lib.getExe agent-ls} --agent ${sessions} "$@"
                fi
              ''}
              ${loadGhToken}
              ${lib.concatMapStringsSep "\n" (d: ''mkdir -p "$HOME/${d}"'') dirs}
              ${lib.concatMapStringsSep "\n" (f: ''[ -e "$HOME/${f}" ] || echo '{}' > "$HOME/${f}"'') files}
              exec agent-jail ${writeable} "$@" -- ${command}
            '';
          }
        );
      claudius = mkJail {
        name = "claudius";
        dirs = [ ".claude" ];
        files = [ ".claude.json" ];
        sessions = "claude";
        command = "claude --dangerously-skip-permissions";
      };
      antigravity-jail = mkJail {
        name = "agy-jail";
        dirs = [ ".gemini" ];
        command = "agy --dangerously-skip-permissions";
      };
      codex-jail = mkJail {
        name = "codex-jail";
        dirs = [ ".codex" ];
        command = "codex --dangerously-bypass-approvals-and-sandbox";
      };
      stateDirs = [
        ".claude"
        ".codex"
        ".gemini"
      ];
    in
    {
      nixpkgs.config.allowUnfree = true;
      home.packages = with pkgs; [
        antigravity-cli
        antigravity-jail
        claude-code
        claudius
        codex
        codex-jail
        gh
      ];
      ephemeralRoot.persist.directories = stateDirs;
      backup.directories = stateDirs;
    };
}
