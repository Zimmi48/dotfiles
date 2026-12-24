# The personal assistant. Its units, their sandbox and the block of outgoing
# mail are in its repository's NixOS module (the flake input `assistant`,
# services.assistant); this is the instance, and the workflow of the notes
# that isn't the assistant's.
#
# Its code runs from a private checkout, ~/git/assistant, so that it can
# change without a rebuild: the units run it from there, read-only. That
# checkout is only updated with its `bin/deploy`, which runs its tests
# first. Only a new dependency, or a change of the module, needs a rebuild
# (after `nix flake update assistant`).
#
# The units run as the user, but see nothing of the home directory besides
# what they need (`ProtectHome = "tmpfs"`, then bind mounts).
{
  config,
  lib,
  pkgs,
  assistant,
  ...
}:

let
  home = config.users.users.theo.home;
  notesDir = "${home}/git/notes";
  # The central notes repository (bare), which the laptops push to.
  notesBare = "${home}/git/notes.git";
  # GitHub's host key (https://api.github.com/meta): with its home hidden,
  # ssh doesn't see the user's known_hosts.
  githubKnownHosts = pkgs.writeText "github-known-hosts" ''
    github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
  '';
  # This must work while the user's SSH key is locked, hence a
  # passphrase-less deploy key, created by hand: GitHub limits it to the
  # notes repository.
  notesDeployKey = "${home}/.ssh/notes-deploy-key";
  gitSshCommand = lib.escapeShellArgs [
    "ssh"
    "-F"
    "/dev/null"
    "-i"
    notesDeployKey
    "-o"
    "IdentitiesOnly=yes"
    "-o"
    "BatchMode=yes"
    "-o"
    "UserKnownHostsFile=${githubKnownHosts}"
  ];
in
{
  imports = [ assistant.nixosModules.default ];

  services.assistant = {
    enable = true;
    user = "theo";
    codeDir = "${home}/git/assistant";
    # Root only. config.toml: account, folder names and limits (see the
    # repository's config.example.toml); secrets.env: the secrets, in the
    # format of EnvironmentFile= (names in the repository's
    # src/assistant/config.py; the dashboard's hash from
    # `assistant hash-password`, the session secret e.g. from
    # `openssl rand -hex 32`).
    credentialsDir = "/persist/etc/assistant";
    # The user's git configuration (identity of the commits).
    extraReadOnlyPaths = [ "${home}/.config/git" ];
    # The notes: read at today's branch in the central repository, written
    # through the assistant's clone, /var/lib/assistant/notes, which pushes
    # there.
    notes.repository = notesBare;
    # Before the night run, every night (assistant-notes-night, which
    # assistant-night pulls in): commit and push ~/git/notes, squash the day
    # branches into `main`, start today's with its daily note from the Foam
    # template (not filled in; none on days off nor during the vacations set
    # on the dashboard), push `main` to `backup` (GitHub, with the deploy
    # key), and move ~/git/notes to today's branch. It works in its own clone,
    # /var/lib/assistant/notes-night; its summary is on the dashboard. Does
    # nothing until the central repository, ~/git/notes.git, exists.
    notes.night = {
      enable = true;
      dailyNote = true;
      syncCheckout = notesDir;
      backup = "git@github.com:Zimmi48/notes";
      environment.GIT_SSH_COMMAND = gitSshCommand;
      readOnlyPaths = [ notesDeployKey ];
    };
    # Addresses on the LAN or the tailnet that the night run needs (e.g. a
    # model server's tailnet address); everything else private is denied to
    # it.
    night.allowedAddresses = [ ];
    # The dashboard, on the tailnet only (config.toml: host 0.0.0.0, port
    # 8016).
    dashboard.firewallInterfaces = [ "tailscale0" ];
    # The MCP service (assistant-mcp): the search of the notes and of
    # Thunderbird's local mail folders, and the calendars, as tools for the
    # night run (127.0.0.1:8014) and for OpenClaw (127.0.0.1:8017, config.toml
    # [mcp]; no token on loopback, so no ASSISTANT_MCP_TOKEN in secrets.env).
    # Its keyword index is in the (impermanent) cache: after a reboot, it is
    # rebuilt from scratch, which takes about a minute. Thunderbird must run
    # here to keep the mail current. The notes are written on several
    # machines: they are pulled (fast-forward only) before each refresh.
    # After a deploy, restart it to run the new code.
    mcp.enable = true;
    search = {
      inherit notesDir;
      pullNotes = true;
      thunderbirdDir = "${home}/.thunderbird";
    };
  };

  # The MCP service pulls the notes with the deploy key, from the central
  # repository once the notes use day branches (the module binds it,
  # notes.repository; notes-sync otherwise keeps the notes current anyway).
  systemd.services.assistant-mcp = {
    environment.GIT_SSH_COMMAND = gitSshCommand;
    serviceConfig.BindReadOnlyPaths = lib.mkAfter [ notesDeployKey ];
  };

  environment.persistence."/persist".directories = [
    {
      directory = "/var/lib/assistant";
      user = "theo";
      group = "users";
      mode = "0700";
    }
  ];

  # By default Thunderbird only keeps INBOX up to date; the MCP service
  # reads every local folder, so keep them all current.
  home-manager.users.theo.programs.thunderbird.settings."mail.server.default.check_all_folders_for_new" =
    true;
}
