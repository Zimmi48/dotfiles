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
  # The central notes repository (bare), which the laptops push to, and the
  # worktree of ~/git/notes where notes-night squashes (detached HEAD).
  notesBare = "${home}/git/notes.git";
  notesWorktree = "${home}/git/notes-assistant";
  # The assistant's own clone of the central repository, in its state
  # directory, where it writes approved additions (day branches) and
  # suggestions (assistant/suggestions). Its units make it if it is missing.
  notesClone = "/var/lib/assistant/notes";
  makeNotesClone = pkgs.writeShellScript "make-notes-clone" ''
    if [ -d ${notesBare} ] && [ ! -e ${notesClone} ]; then
      exec 9> /var/lib/assistant/notes-writer.lock
      ${pkgs.util-linux}/bin/flock 9
      if [ ! -e ${notesClone} ]; then
        rm -rf ${notesClone}.new
        ${pkgs.git}/bin/git clone --quiet ${notesBare} ${notesClone}.new
        mv ${notesClone}.new ${notesClone}
      fi
    fi
  '';
  notes-tools = pkgs.callPackage ./notes { };
  # A push to the central repository only writes objects and refs: what git
  # runs or reads as settings there (hooks, among them the update hook that
  # guards `main`, config, info/) stays read-only for the units that push.
  # "-": it may not exist yet.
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
    ProtectKernelLogs = true;
    ProtectClock = true;
    ProtectHostname = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    SystemCallFilter = [ "@system-service" ];
    # MemoryDenyWriteExecute is set per unit: not for notes-night, whose
    # foam-cli runs on Node.js (a JIT).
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
  # /persist/etc/assistant/ (root only) contains, given to the units as
  # credentials (not environment variables, which the user's other processes
  # can read in /proc):
  # - config.toml: account, folder names and limits (see the repository's
  #   config.example.toml);
  # - secrets.env: the secrets, `ASSISTANT_IMAP_PASSWORD=...` lines in the
  #   format of EnvironmentFile= (names in the repository's
  #   src/assistant/config.py; the dashboard's hash from
  #   `assistant hash-password`, the session secret e.g. from
  #   `openssl rand -hex 32`). Given as one credential, which the assistant
  #   parses itself.
  assistantService = command: {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.ASSISTANT_CONFIG = "%d/config.toml";
    # The notes reader and writers run git.
    path = [ pkgs.git ];
    serviceConfig = confinement // {
      ExecStart = lib.escapeShellArgs [
        "${assistantPython}/bin/python3"
        "-I"
        "-B"
        "${codeDir}/bin/assistant"
        command
      ];
      LoadCredential = map (name: "${name}:/persist/etc/assistant/${name}") [
        "config.toml"
        "secrets.env"
      ];
      # Python doesn't need writable and executable memory (no JIT).
      MemoryDenyWriteExecute = true;
      StateDirectory = "assistant";
      StateDirectoryMode = "0700";
      # The notes: read at today's branch in the central repository, written
      # through the assistant's clone, which pushes there ("-": it may not
      # exist yet).
      BindPaths = [ "-${notesBare}" ];
      ExecStartPre = [ makeNotesClone ];
      BindReadOnlyPaths = confinement.BindReadOnlyPaths ++ notesBareGuards;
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
  # Nothing these units run can send an email (ports 25, 465 and 587).
  imports = [
    (import ./assistant-mail-block.nix [
      "assistant-dashboard"
      "assistant-night"
      "notes-night"
      "notes-mail-search"
      "weekly-review"
    ])
  ];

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

  # The night run, before the owner gets up, every night (mail comes at
  # weekends too; without a day branch it reads the notes' `main`).
  systemd.services.assistant-night = lib.recursiveUpdate (assistantService "night") {
    description = "Assistant: night run";
    serviceConfig.Type = "oneshot";
  };
  systemd.timers.assistant-night = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 04:00:00";
  };

  # Before it on working days, from Monday to Friday (branches and daily notes go together:
  # weekend notes stay on Friday's branch, squashed with it on Monday):
  # squash the day branches of the notes into `main`, start today's with its
  # daily note from the Foam template (not filled in), push `main` to
  # `backup` (GitHub, with the deploy key), and move ~/git/notes to today's
  # branch (notes/notes-night).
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
    serviceConfig = confinement // {
      Type = "oneshot";
      # 2: a conflict, written in the summary for the dashboard.
      SuccessExitStatus = 2;
      ExecStart = pkgs.writeShellScript "notes-night" ''
        ${notes-tools.night}/bin/notes-night ${notesWorktree} --daily-note \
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
    timerConfig.OnCalendar = "Mon..Fri *-*-* 03:30:00";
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
      MemoryDenyWriteExecute = true;
      # The review covers the commits of all machines: with day branches,
      # notes-sync; before (on `main`, where notes-sync does nothing), pull.
      ExecStartPre = [
        "${notes-tools}/bin/notes-sync ${notesDir}"
        "${pkgs.git}/bin/git pull --quiet --ff-only"
      ];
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
      # "-": the central repository may not exist yet.
      BindPaths = [
        notesDir
        "-${notesBare}"
      ];
      BindReadOnlyPaths =
        confinement.BindReadOnlyPaths
        ++ [
          notesDeployKey
          # Email counts, from Thunderbird's local indexes.
          "${home}/.thunderbird"
        ]
        ++ notesBareGuards;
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
          # Where it pulls from once the notes use day branches ("-": it may
          # not exist yet). notes-sync then keeps the notes current anyway.
          "-${notesBare}"
          notesDeployKey
          "${home}/.thunderbird"
        ];
        MemoryDenyWriteExecute = true;
        Nice = 10;
        IOSchedulingClass = "idle";
        Restart = "on-failure";
      };
    };
}
