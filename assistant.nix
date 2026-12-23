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
  # The central notes repository (bare), which the laptops push to, and the
  # worktree of ~/git/notes where notes-night squashes (detached HEAD).
  notesBare = "${home}/git/notes.git";
  notesWorktree = "${home}/git/notes-assistant";
  notes-tools = pkgs.callPackage ./notes { };
  # A push to the central repository only writes objects and refs: what git
  # runs or reads as settings there (hooks, among them the update hook that
  # guards `main`, config, info/) stays read-only for the units that push.
  # "-": it may not exist yet. (The module does the same for its units.)
  notesBareGuards = [
    "-${notesBare}/hooks"
    "-${notesBare}/config"
    "-${notesBare}/info"
  ];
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
  # The sandbox of the assistant's units, for notes-night.
  confinement = config.services.assistant.hardening;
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
    # Nothing these units run can send an email (ports 25, 465 and 587):
    # the module's, and notes-night.
    mailBlock.extraUnits = [ "notes-night" ];
  };

  # The MCP service pulls the notes with the deploy key, from the central
  # repository once the notes use day branches (the module binds it,
  # notes.repository; notes-sync otherwise keeps the notes current anyway).
  systemd.services.assistant-mcp = {
    environment.GIT_SSH_COMMAND = gitSshCommand;
    serviceConfig.BindReadOnlyPaths = lib.mkAfter [ notesDeployKey ];
  };

  # Before the night run, every night: squash the day branches of the notes
  # into `main`, start today's with its daily note from the Foam template
  # (not filled in), push `main` to `backup` (GitHub, with the deploy key),
  # and move ~/git/notes to today's branch (notes/notes-night). No daily note
  # on Saturdays and Sundays, nor on the days of the owner's vacations, which
  # the assistant's dashboard writes to /var/lib/assistant/vacations.json;
  # the rest goes on.
  # It works in a worktree of ~/git/notes kept for it, ~/git/notes-assistant.
  # Its summary, for the assistant: /var/lib/assistant/notes-night.json.
  # Does nothing until the central repository, ~/git/notes.git, exists.
  systemd.services.notes-night = {
    description = "Notes: squash the day branches, start today's";
    unitConfig.ConditionPathExists = [
      notesBare
      notesWorktree
    ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    before = [ "assistant-night.service" ];
    environment.GIT_SSH_COMMAND = gitSshCommand;
    # No MemoryDenyWriteExecute: its foam-cli runs on Node.js (a JIT).
    serviceConfig = confinement // {
      Type = "oneshot";
      # 2: a conflict, written in the summary for the dashboard.
      SuccessExitStatus = 2;
      ExecStart = pkgs.writeShellScript "notes-night" ''
        ${notes-tools.night}/bin/notes-night ${notesWorktree} --daily-note \
          --vacations /var/lib/assistant/vacations.json \
          --sync ${notesDir} --day ${notesDir} \
          > /var/lib/assistant/notes-night.json.new
        status=$?
        mv /var/lib/assistant/notes-night.json.new /var/lib/assistant/notes-night.json
        exit $status
      '';
      StateDirectory = "assistant";
      StateDirectoryMode = "0700";
      BindPaths = [
        notesDir
        notesBare
        notesWorktree
      ];
      BindReadOnlyPaths = confinement.BindReadOnlyPaths ++ [ notesDeployKey ] ++ notesBareGuards;
    };
  };
  systemd.timers.notes-night = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 03:30:00";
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
