# A VM test of assistant-mail-block.nix: a blocked unit can't reach the
# mail ports, but can reach others; the same user outside it can reach all.
# nix build .#checks.x86_64-linux.assistant-mail-block
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "assistant-mail-block";
  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ (import ../assistant-mail-block.nix [ "blocked" ]) ];
      # The firewall as on the real host (iptables backend).
      networking.firewall.enable = true;
      users.users.alice.isNormalUser = true;
      environment.systemPackages = [ pkgs.netcat-openbsd ];
      systemd.services =
        let
          listen = port: {
            wantedBy = [ "multi-user.target" ];
            serviceConfig.ExecStart = "${pkgs.netcat-openbsd}/bin/nc -lk 127.0.0.1 ${toString port}";
          };
          probe = {
            serviceConfig = {
              Type = "oneshot";
              User = "alice";
              ExecStart = pkgs.writeShellScript "probe" ''
                for port in 25 465 587 8080; do
                  if ${pkgs.netcat-openbsd}/bin/nc -z -w 3 127.0.0.1 $port; then
                    echo "$port open"
                  else
                    echo "$port blocked"
                  fi
                done > /tmp/probe-$1
              '';
            };
          };
        in
        {
          l25 = listen 25;
          l465 = listen 465;
          l587 = listen 587;
          l8080 = listen 8080;
          blocked = probe // {
            serviceConfig = probe.serviceConfig // {
              ExecStart = "${probe.serviceConfig.ExecStart} blocked";
              PrivateTmp = false;
            };
          };
          free = probe // {
            serviceConfig = probe.serviceConfig // {
              ExecStart = "${probe.serviceConfig.ExecStart} free";
            };
          };
        };
    };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    for port in (25, 465, 587, 8080):
        machine.wait_for_open_port(port)
    machine.succeed("systemctl start blocked free")
    assert machine.succeed("cat /tmp/probe-blocked").split("\n")[:4] == [
        "25 blocked", "465 blocked", "587 blocked", "8080 open"], machine.succeed("cat /tmp/probe-blocked")
    assert machine.succeed("cat /tmp/probe-free").split("\n")[:4] == [
        "25 open", "465 open", "587 open", "8080 open"]
    # Restarted: a new cgroup, still blocked.
    machine.succeed("systemctl restart blocked")
    assert machine.succeed("head -1 /tmp/probe-blocked").strip() == "25 blocked"
    # The same user, outside the unit.
    machine.succeed("su alice -c '${pkgs.netcat-openbsd}/bin/nc -z -w 3 127.0.0.1 25'")
  '';
}
