# Blocks outgoing mail (TCP ports 25, 465 and 587) for some units only, so
# that nothing they run can send an email, while the user's own programs
# (which run as the same user) still can. systemd puts each unit's control
# group in an nftables set when it starts (NFTSet=); a table of its own
# rejects these ports for that set. It sits next to the firewall, whatever
# its backend. Tested by tests/assistant-mail-block.nix.
#
# Usage, in imports: (import ./assistant-mail-block.nix [ "unit-a" "unit-b" ])
units:
{ lib, pkgs, ... }:
let
  rules = pkgs.writeText "assistant-mail-block.nft" ''
    table inet assistant_mail
    delete table inet assistant_mail
    table inet assistant_mail {
      set units {
        type cgroupsv2
      }
      chain output {
        type filter hook output priority filter; policy accept;
        socket cgroupv2 level 2 @units meta l4proto tcp th dport { 25, 465, 587 } reject with tcp reset
      }
    }
  '';
in
{
  systemd.services = {
    assistant-mail-block = {
      description = "Block outgoing mail for the assistant's units";
      wantedBy = [ "multi-user.target" ];
      before = map (u: "${u}.service") units;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.nftables}/bin/nft -f ${rules}";
        ExecStop = "${pkgs.nftables}/bin/nft delete table inet assistant_mail";
      };
    };
  }
  // lib.genAttrs units (_: {
    # Not started without the table: the set must exist when the unit starts.
    requires = [ "assistant-mail-block.service" ];
    after = [ "assistant-mail-block.service" ];
    serviceConfig.NFTSet = "cgroup:inet:assistant_mail:units";
  });
}
