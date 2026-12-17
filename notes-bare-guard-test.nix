# A VM test of the binds the assistant's units use for the central notes
# repository (assistant.nix): they can push to it, but not change its
# hooks, config or info/.
# nix build .#checks.x86_64-linux.notes-bare-guard
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "notes-bare-guard";
  nodes.machine = {
    environment.systemPackages = [ pkgs.git ];
    systemd.services.pusher = {
      path = [ pkgs.git ];
      environment = {
        HOME = "/tmp";
        GIT_AUTHOR_NAME = "t";
        GIT_AUTHOR_EMAIL = "t@x";
        GIT_COMMITTER_NAME = "t";
        GIT_COMMITTER_EMAIL = "t@x";
      };
      serviceConfig = {
        Type = "oneshot";
        ProtectSystem = "strict";
        BindPaths = [
          "/srv/notes.git"
          "/srv/clone"
        ];
        BindReadOnlyPaths = [
          "/srv/notes.git/hooks"
          "/srv/notes.git/config"
          "/srv/notes.git/info"
        ];
        ExecStart = pkgs.writeShellScript "push" ''
          set -u
          cd /srv/clone
          echo x >> a.md && git add a.md && git commit -qm x
          git push -q origin HEAD:refs/heads/day/x && echo push-ok > /srv/clone/result
          for f in /srv/notes.git/hooks/update /srv/notes.git/config /srv/notes.git/info/attributes; do
            if echo 'exit 0' > "$f" 2>/dev/null; then echo "wrote $f" >> /srv/clone/result; fi
          done
          git --git-dir=/srv/notes.git config core.hooksPath /tmp 2>/dev/null && echo "config set" >> /srv/clone/result
          true
        '';
      };
    };
  };
  testScript = ''
    machine.succeed(
        "mkdir -p /srv && git init -q --bare /srv/notes.git",
        "printf '#!/bin/sh\\nexit 0\\n' > /srv/notes.git/hooks/update && chmod +x /srv/notes.git/hooks/update",
        "touch /srv/notes.git/info/attributes",
        "git clone -q /srv/notes.git /srv/clone",
        "cd /srv/clone && git -c user.name=t -c user.email=t@x commit -q --allow-empty -m init && git push -q origin HEAD:refs/heads/main",
    )
    machine.succeed("systemctl start pusher")
    assert machine.succeed("cat /srv/clone/result").split() == ["push-ok"], machine.succeed("cat /srv/clone/result")
    machine.succeed("git --git-dir=/srv/notes.git rev-parse day/x")
    assert "core.hooksPath" not in machine.succeed("cat /srv/notes.git/config")
  '';
}
