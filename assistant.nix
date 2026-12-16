# The personal assistant's units. Its code is in a private repository,
# ~/git/assistant, so that it can change without a rebuild: the units run
# it from there, read-only. That checkout is only updated with its
# `bin/deploy`, which runs its tests first. Only a new dependency needs a
# change here.
#
# The units run as the user, but see nothing of the home directory besides
# what they need (`ProtectHome = "tmpfs"`, then bind mounts).
{
  config,
  lib,
  pkgs,
  llamaLargeModel,
  ...
}:

let
  home = config.users.users.theo.home;
  codeDir = "${home}/git/assistant";
  notesDir = "${home}/git/notes";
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
  # Hardening shared by the units.
  confinement = {
    User = "theo";
    ProtectSystem = "strict";
    ProtectHome = "tmpfs";
    BindReadOnlyPaths = [
      codeDir
      # The user's git configuration (identity of the commits).
      "${home}/.config/git"
    ];
    PrivateTmp = true;
    PrivateDevices = true;
    NoNewPrivileges = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
  };

  # The assistant's service. Its Python environment must match the list in
  # the repository's flake.nix.
  assistantPython = pkgs.python3.withPackages (
    ps: with ps; [
      caldav
      icalendar
      imap-tools
      itsdangerous
      jinja2
      mcp
      openai
      pydantic
      pydantic-ai-slim
      recurring-ical-events
      starlette
      uvicorn
    ]
  );
  assistantPort = 8016;
  # /persist/etc/assistant/ (root only) contains:
  # - config.toml: account, folder names and limits (see the repository's
  #   config.example.toml), given to the units as a credential;
  # - secrets.env: ASSISTANT_IMAP_USER, ASSISTANT_IMAP_PASSWORD,
  #   ASSISTANT_DASHBOARD_PASSWORD_HASH (from `assistant hash-password`) and
  #   ASSISTANT_SESSION_SECRET (e.g. `openssl rand -hex 32`).
  assistantService = command: {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.ASSISTANT_CONFIG = "%d/config.toml";
    serviceConfig = confinement // {
      ExecStart = lib.escapeShellArgs [
        "${assistantPython}/bin/python3"
        "-I"
        "-B"
        "${codeDir}/bin/assistant"
        command
      ];
      EnvironmentFile = "/persist/etc/assistant/secrets.env";
      LoadCredential = "config.toml:/persist/etc/assistant/config.toml";
      StateDirectory = "assistant";
      StateDirectoryMode = "0700";
      # Mail, models and the tailnet only: no other address family.
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      UMask = "0077";
    };
  };
in
{
  # The dashboard, on the tailnet only, which also runs what is approved.
  systemd.services.assistant-dashboard = lib.recursiveUpdate (assistantService "dashboard") {
    description = "Assistant: dashboard and executor";
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Restart = "on-failure";
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ assistantPort ];

  # E.g. `assistant hash-password`. The commands that need the secrets run
  # as units instead: `sudo systemctl start assistant-night`.
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "assistant" ''
      exec ${assistantPython}/bin/python3 -I -B ${codeDir}/bin/assistant "$@"
    '')
  ];

  # The night run, before the owner gets up, on working days.
  systemd.services.assistant-night = lib.recursiveUpdate (assistantService "night") {
    description = "Assistant: night run";
    serviceConfig.Type = "oneshot";
  };
  systemd.timers.assistant-night = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "Mon..Fri *-*-* 04:00:00";
  };

  environment.persistence."/persist".directories = [
    {
      directory = "/var/lib/assistant";
      user = "theo";
      group = "users";
      mode = "0700";
    }
  ];

  # Every Monday night, draft a review of the previous week's daily notes
  # in ~/git/notes/review/, synced through git since the notes are written
  # on several machines.
  # By default Thunderbird only keeps INBOX up to date, but the review counts
  # emails in all folders from its local indexes.
  home-manager.users.theo.programs.thunderbird.settings."mail.server.default.check_all_folders_for_new" =
    true;
  systemd.timers.weekly-review = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "Mon *-*-* 02:00:00";
  };
  systemd.services.weekly-review = {
    description = "Weekly review of the daily notes, by a local LLM";
    # Not just `requires`: if the server dies, stop waiting for it.
    bindsTo = [ "llama-cpp-large.service" ];
    wants = [ "network-online.target" ];
    after = [
      "llama-cpp-large.service"
      "network-online.target"
    ];
    path = [
      pkgs.git
      pkgs.openssh
    ];
    environment.GIT_SSH_COMMAND = gitSshCommand;
    serviceConfig = confinement // {
      Type = "oneshot";
      WorkingDirectory = notesDir;
      # The review covers the commits of all machines.
      ExecStartPre = "${pkgs.git}/bin/git pull --quiet --ff-only";
      ExecStart = lib.escapeShellArgs [
        "${pkgs.python3}/bin/python3"
        "-I"
        "-B"
        "${codeDir}/weekly-review/weekly-review.py"
        "--notes-dir"
        notesDir
        "--endpoint"
        "http://127.0.0.1:8013"
        "--model"
        llamaLargeModel
      ];
      BindPaths = [ notesDir ];
      BindReadOnlyPaths = confinement.BindReadOnlyPaths ++ [
        notesDeployKey
        # Email counts, from Thunderbird's local indexes.
        "${home}/.thunderbird"
      ];
    };
  };

  # Read-only search of the notes and of Thunderbird's local mail folders,
  # as tools (MCP) for OpenClaw. Its keyword index is in the (impermanent)
  # cache: after a reboot, it is rebuilt from scratch, which takes about a
  # minute. Thunderbird must run here to keep the mail current. The notes
  # are written on several machines: they are pulled (fast-forward only)
  # before each refresh. After a deploy, restart it to run the new code.
  systemd.services.notes-mail-search =
    let
      # The script uses the MCP SDK 2.x API (MCPServer, FastMCP in 1.x).
      python = pkgs.python3.withPackages (ps: [ ps.mcp ]);
    in
    {
      description = "Search of the notes and emails, for the local LLM (MCP server)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      path = [
        pkgs.git
        pkgs.openssh
      ];
      environment.GIT_SSH_COMMAND = gitSshCommand;
      serviceConfig = confinement // {
        ExecStart = lib.escapeShellArgs [
          "${python}/bin/python3"
          "-I"
          "-B"
          "${codeDir}/notes-mail-search/notes-mail-search.py"
          "serve"
          "--notes-dir"
          notesDir
          "--pull-notes"
          "--thunderbird-dir"
          "${home}/.thunderbird"
          "--db"
          "/var/cache/notes-mail-search/index.sqlite"
          "--port"
          "8014"
        ];
        CacheDirectory = "notes-mail-search";
        BindPaths = [ notesDir ];
        BindReadOnlyPaths = confinement.BindReadOnlyPaths ++ [
          notesDeployKey
          "${home}/.thunderbird"
        ];
        Nice = 10;
        IOSchedulingClass = "idle";
        Restart = "on-failure";
      };
    };
}
