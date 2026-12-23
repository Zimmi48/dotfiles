{
  stateVersion,
  unstable,
  unfree-stable,
  unfree-unstable,
  extraImports ? [ ],
}:

{
  config,
  lib,
  pkgs,
  vscode-extensions,
  llamaLargeModel,
  pinned-zotero,
  assistant,
  ...
}:

let
  notes-tools = pkgs.callPackage ./notes { };
  notesDir = "${config.home.homeDirectory}/git/notes";
in
{
  imports = extraImports;

  # Home Manager-side Impermanence: as of the currently pinned impermanence
  # version, this uses real kernel bind mounts (the old bindfs/FUSE-based
  # implementation was removed), so it's exactly as reliable as the NixOS-side
  # `environment.persistence` module
  home.persistence."/persist" = {
    files = [
      ".bash_history"
      ".config/gh/hosts.yml"
    ];
    directories = [
      ".android"
      ".cache/chromium"
      ".cache/dune"
      ".cache/thunderbird"
      ".cache/zotero"
      ".cert"
      ".claude"
      ".config/chromium"
      ".config/Code"
      ".config/mozilla"
      ".config/Signal"
      ".config/VSCodium"
      "Documents"
      "git"
      ".gnupg"
      ".local/share/direnv/allow"
      ".local/share/keyrings"
      ".local/share/opencode"
      ".local/share/TelegramDesktop"
      ".local/state/wireplumber"
      ".ollama/models"
      ".opam"
      ".password-store"
      ".ssh"
      ".thunderbird"
      ".vscode"
      ".vscode-oss"
      ".zotero"
      "Zotero"
    ];
  };

  programs = rec {
    # Bash configuration
    bash = {
      enable = true;
      enableCompletion = true;
      historyControl = [ "ignorespace" ];
      initExtra = ''
        # Auto-completion of git aliases
        function _git_delete() {
          _git_branch
        }
        function _git_delete_hard() {
          _git_branch
        }
      '';
      shellAliases.sudo = "sudo -A";
    };

    claude-code = {
      enable = true;
      package = unfree-unstable.claude-code;
      rulesDir = ./claude-rules;
      settings = {
        includeCoAuthoredBy = false;
        # A bell rings in any terminal, also over SSH, when Claude Code needs
        # attention ("auto" only notifies in a few terminals).
        preferredNotifChannel = "terminal_bell";
        theme = "dark";
      };
    };

    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };

    # Emacs configuration
    emacs = {
      enable = true;
      extraConfig = ''
        (electric-indent-mode -1) ; Disable eletric ident
        (setq-default indent-tabs-mode nil) ; Never use tabs
        (tool-bar-mode -1) ; Disable the tool bar
        (setq initial-scratch-message nil) ; Disable the scratch message
        (setq column-number-mode t) ; Show the column number
        (setq show-paren-mode t) ; Match parentheses
        (setq save-abbrevs 'silently)
        (setq org-cycle-separator-lines 1) ; Org mode: add a line between headings
      '';
    };

    # gh configuration
    gh = {
      enable = true;
      package = unstable.gh;
      settings.git_protocol = "ssh";
    };

    # Git configuration
    git = {
      enable = true;
      lfs.enable = true;
      package = unstable.git;
      signing.key = "F1744A0942F536C7";
      settings = {
        user.name = "Théo Zimmermann";
        user.email = "theo.zimmermann@telecom-paris.fr";
        alias = {
          fix = "commit -a --amend --no-edit";
          newbranch = "checkout -b";
          clone-fork = "! ${./git-clone-fork.sh}";
          delete = "! f() { git branch -d $1 && git push origin -d $1; }; f";
          delete-hard = "! f() { git branch -D $1 && git push origin -d $1; }; f";
        };
        log.mailmap = true;
        pull.ff = "only";
        push.default = "current";
        remote.pushdefault = "origin";
        init.defaultBranch = "main";
      };
    };

    jujutsu = {
      enable = true;
      package = unstable.jujutsu;
      settings = {
        user = with git.settings.user; {
          inherit name email;
        };
        ui.default-command = "log";
        signing = {
          behavior = "drop";
          backend = "gpg";
          backends.gpg.program = "${pkgs.gnupg}/bin/gpg";
        };
        revsets.git-sign-on-push = "~signed() & mine()";
        git = {
          fetch = [
            "upstream"
            "origin"
          ];
          push = "origin";
        };
      };
    };

    # Thunderbird configuration
    thunderbird = {
      enable = true;
      package = pkgs.thunderbird-esr;
      nativeMessagingHosts = [
        pkgs.external-editor-revived
      ];
      # External Editor Revived extension needs settings to be manually set:
      # Editor: Custom
      # Shell: sh
      # Command template: codium --wait "/path/to/temp.eml"
      profiles.default.isDefault = true;
      settings = {
        "calendar.view.dayendhour" = 18; # End of the day at 18:00
        "calendar.view.daystarthour" = 9; # Start of the day at 9:00
        "calendar.week.start" = 1; # Start the week on Monday
        "extensions.activeThemeID" = "thunderbird-compact-dark@mozilla.org";
        "intl.regional_prefs.use_os_locales" = true; # Use local date and time formats
        "mail.biff.play_sound" = false; # Disable new mail sound
        "mail.biff.show_alert" = false; # Disable new mail alert
        "mail.identity.default.archive_granularity" = 0; # Use a single flat archive folder
        "mail.shell.checkDefaultClient" = false; # Declarative mimeapps.list is read-only
        "mail.identity.default.compose_html" = false; # New identities should compose in plain text
        "mail.pane_config.dynamic" = 2; # Vertical layout
        "mail.spam.logging.enabled" = true;
        "mail.spam.manualMark" = true;
        "mail.spam.version" = 1;
        "mailnews.confirm.moveFoldersToTrash" = true; # Confirm when moving folders to trash
        "mailnews.tags.1_closed.color" = "#986a44";
        "mailnews.tags.1_closed.tag" = "1_closed";
        "mailnews.tags.2_assign.color" = "#9141ac";
        "mailnews.tags.2_assign.tag" = "2_assign";
        "mailnews.tags.3_mention.color" = "#e01b24";
        "mailnews.tags.3_mention.tag" = "3_mention";
        "mailnews.tags.4_team_mention.color" = "#ff7800";
        "mailnews.tags.4_team_mention.tag" = "4_team_mention";
        "mailnews.tags.5_review_requested.color" = "#f6d32d";
        "mailnews.tags.5_review_requested.tag" = "5_review_requested";
        "mailnews.tags.6_author.color" = "#33d17a";
        "mailnews.tags.6_author.tag" = "6_author";
        "mailnews.tags.version" = 2;
        "spellchecker.dictionary" = "en-US,fr";
      };
    };

    # urxvt configuration
    urxvt = {
      enable = true;
      scroll.bar.enable = false;
      fonts = [ "xft:DejaVu Sans Mono:size=11" ];
      extraConfig = {
        perl-ext-common = "default,matcher,font-size";
        url-launcher = "firefox";
        "matcher.button" = "1";
        # A bell (e.g. Claude Code's terminal_bell notifications, also from
        # an SSH session) marks the window urgent in i3.
        urgentOnBell = true;
      };
    };

    # VS Codium configuration with llama-cpp-vscode
    vscodium = {
      enable = true;
      mutableExtensionsDir = false;
      # lowPrio avoids a buildEnv conflict with the vscode package below:
      # both ship a lib/vscode/locales directory whose content can diverge
      # between the two, and priority tells buildEnv which one wins.
      package = lib.lowPrio unstable.vscodium;
      profiles.default = {
        enableExtensionUpdateCheck = false;
        enableUpdateCheck = false;
        extensions =
          (with unstable.vscode-extensions; [
            foam.foam-vscode
            yzhang.markdown-all-in-one # Recommended by Foam
          ])
          ++ (with vscode-extensions.extensions.x86_64-linux.open-vsx; [
            ggml-org.llama-vscode
          ])
          ++ (with vscode-extensions.extensions.x86_64-linux.vscode-marketplace; [
            ondohotola.betterbird-external-editor
          ])
          # Opens the assistant's mid: links (email links in the notes) in
          # the mail client: VSCodium can't open them on its own.
          ++ [ assistant.packages.x86_64-linux.vscodium-mid-links ];
        userSettings = {
          "editor.unicodeHighlight.nonBasicASCII" = false;
          "editor.wordWrap" = "on";
          "editor.wordWrapColumn" = 72;
          "eml.autoWrap.enabled" = false;
          "extensions.autoUpdate" = "off";
          "git.confirmSync" = false;
          "git.openRepositoryInParentFolders" = "always";
          "git.postCommitCommand" = "sync";
          "llama-vscode.ask_install_llamacpp" = false;
          # Servers defined in dell-precision-theo.nix, reached over Tailscale
          # (MagicDNS resolves the bare hostname; on dell-precision-theo
          # itself, /etc/hosts resolves it to 127.0.0.2 instead).
          "llama-vscode.endpoint" = "http://dell-precision-theo:8012";
          "llama-vscode.endpoint_chat" = "http://dell-precision-theo:8011";
          "llama-vscode.endpoint_tools" = "http://dell-precision-theo:8011"; # Identical to the chat model
          "llama-vscode.endpoint_embeddings" = "http://dell-precision-theo:8010";
          # The chat/tools server routes requests to the model they name: this
          # is its default model. The other servers ignore this name.
          "llama-vscode.ai_model" = llamaLargeModel;
          "llama-vscode.n_suffix" = 256; # Useful to get thread context when writing emails
          "llama-vscode.agents_list" = [
            {
              name = "RAG agent";
              description = "Answer questions about the repository using its indexed notes and source files.";
              systemInstruction = [
                "You are a read-only research assistant for the user's personal knowledge base."
                "Your job is to answer questions using information contained in the repository."
                ""
                "IMPORTANT: For any question about the user's notes or repository, ALWAYS call search_source FIRST."
                "Do not answer from general knowledge when the answer could be in the repository."
                ""
                "Use search_source to find relevant notes."
                "Use read_file only when you need additional context from a file returned by search_source."
                ""
                "Never invent facts that are not supported by the repository."
                "When the repository does not contain enough evidence, explicitly say that."
              ];
              tools = [
                "search_source"
                "read_file"
              ];
            }
          ];
          "llama-vscode.auto_memory_enabled" = false;
          "llama-vscode.rag_enabled" = true;
          # Force disabling all unnecessary tools
          "llama-vscode.tool_ask_user_enabled" = false;
          "llama-vscode.tool_create_agent_enabled" = false;
          "llama-vscode.tool_delegate_task_enabled" = false;
          "llama-vscode.tool_update_todo_list_enabled" = false;
          # llama-vscode insists setting these explicitly
          "llama-vscode.tool_custom_eval_tool_enabled" = false;
          "llama-vscode.tool_custom_tool_enabled" = false;
          "llama-vscode.tool_delete_file_enabled" = false;
          "llama-vscode.tool_edit_file_enabled" = false;
          "llama-vscode.tool_get_diff_enabled" = false;
          "llama-vscode.tool_get_errors_enabled" = false;
          "llama-vscode.tool_list_directory_enabled" = false;
          "llama-vscode.tool_llama_vscode_help_enabled" = false;
          "llama-vscode.tool_multi_edit_file_enabled" = false;
          "llama-vscode.tool_regex_search_enabled" = false;
          "llama-vscode.tool_rename_symbol_enabled" = false;
          "llama-vscode.tool_run_terminal_command_enabled" = false;
          "llama-vscode.tool_search_tools_enabled" = false;
          # These are the only tools that are enabled
          "llama-vscode.tool_read_file_enabled" = true;
          "llama-vscode.tool_search_source_enabled" = true;
          "search.followSymlinks" = false; # Avoid issues with VS Code search eating CPU and memory
          "terminal.integrated.defaultProfile.linux" = "bash";
          "window.restoreWindows" = "none";
          "workbench.colorTheme" = "Dark Modern";
        };
      };
    };

    # VS Code configuration with free and non-free Microsoft extensions
    vscode = {
      enable = true;
      mutableExtensionsDir = false;
      package = unfree-unstable.vscode;
      profiles.default = {
        enableExtensionUpdateCheck = false;
        enableUpdateCheck = false;
        extensions =
          (with unstable.vscode-extensions; [
            eamodio.gitlens
            github.vscode-pull-request-github
            james-yu.latex-workshop
            jnoortheen.nix-ide
            ms-python.python
            ms-toolsai.jupyter
            ms-toolsai.jupyter-keymap
            ms-toolsai.jupyter-renderers
            ms-toolsai.vscode-jupyter-cell-tags
            ms-toolsai.vscode-jupyter-slideshow
            myriad-dreamin.tinymist
            ocamllabs.ocaml-platform
            rocq-prover.vsrocq
            yzhang.markdown-all-in-one # Recommended by Foam
            rust-lang.rust-analyzer
          ])
          ++ (with unfree-unstable.vscode-extensions; [
            anthropic.claude-code
            github.codespaces
            ms-python.vscode-pylance
            ms-vscode-remote.remote-containers
            ms-vscode-remote.remote-ssh
            ms-vsliveshare.vsliveshare
          ])
          ++ (with vscode-extensions.extensions.x86_64-linux.vscode-marketplace; [
            ms-vscode.wasm-wasi-core # Needed by coq-lsp
            ejgallego.coq-lsp
            elm-land.elm-land
            quarto.quarto
          ]);
        keybindings = [
          {
            key = "ctrl+enter";
            command = "editor.debug.action.selectionToRepl";
          }
          {
            key = "ctrl+q";
            command = "-workbench.action.quit";
          }
        ];
        userSettings = {
          "[python]"."editor.formatOnType" = true;
          "[typst-code]"."editor.wordSeparators" = "`~!@#$%^&*()=+[{]}\\|;:'\",.<>/?"; # Auto-added by Typst
          "[typst]" = {
            "editor.formatOnSave" = true;
            "editor.wordSeparators" = "`~!@#$%^&*()=+[{]}\\|;:'\",.<>/?"; # Auto-added by Typst
          };
          "chat.viewSessions.orientation" = "stacked";
          "claudeCode.preferredLocation" = "panel";
          "coq-lsp.updateIgnores" = false;
          "editor.inlineSuggest.enabled" = true; # Copilot
          "editor.unicodeHighlight.nonBasicASCII" = false;
          "editor.wordWrap" = "on";
          "extensions.autoUpdate" = "off";
          "git.confirmSync" = false;
          "git.enableSmartCommit" = true;
          "git.openRepositoryInParentFolders" = "always";
          "git.postCommitCommand" = "sync";
          "github.copilot.enable" = {
            "*" = true;
            plaintext = true;
            markdown = true;
            quarto = true;
            scminput = false;
            yaml = true;
          };
          "githubPullRequests.terminalLinksHandler" = "github";
          "latex-workshop.view.pdf.viewer" = "tab";
          "notebook.output.scrolling" = true;
          "search.followSymlinks" = false; # Avoid issues with VS Code search eating CPU and memory
          "terminal.integrated.defaultProfile.linux" = "bash";
          "tinymist.formatterMode" = "typstyle";
          "window.restoreWindows" = "none";
          "workbench.colorTheme" = "Dark Modern";
        };
      };
    };
  };

  services = {
    blueman-applet.enable = true;

    gpg-agent = {
      enable = true;
      enableSshSupport = true;
      pinentry.package = pkgs.pinentry-qt;
    };

    redshift = {
      enable = true;
      latitude = 48.85341; # Paris
      longitude = 2.3488;
      #provider = "geoclue2";
      tray = true;
    };

    screen-locker = {
      enable = true;
      lockCmd = "${pkgs.xsecurelock}/bin/xsecurelock";
      xautolock.enable = false; # means use xss-lock
      xss-lock.extraOptions = [
        "--notifier=${pkgs.xsecurelock}/libexec/xsecurelock/dimmer"
        "-l" # prevents suspend before locker is started
      ];
    };
  };

  # Commits and pushes the notes a few seconds after each save, and pulls every
  # minute (notes-sync, in notes/). Does nothing until the notes are on a day
  # branch (day/YYYY-MM-DD), nor on a machine without them.
  systemd.user.services.notes-sync = {
    Unit.Description = "Commit, pull and push the notes";
    Service = {
      ExecStart = "${notes-tools}/bin/notes-watch ${notesDir}";
      Restart = "always";
      RestartSec = 60;
    };
    Install.WantedBy = [ "default.target" ];
  };

  xsession = {
    enable = true;
    initExtra = ''
      rfkill block bluetooth
      echo -e '[org/blueman/plugins/powermanager]\nauto-power-on=@mb false' | dconf load /
    '';
    windowManager.i3 = {
      enable = true;
      config = {
        defaultWorkspace = "workspace number 1";
        modifier = "Mod4";
        menu = "i3-dmenu-desktop";
        terminal = "urxvt";
        workspaceAutoBackAndForth = true;
        keybindings = lib.mkOptionDefault {
          "Mod4+p" = "exec xset s activate";
        };
        startup = [
          { command = "${pkgs.xfce4-volumed-pulse}/bin/xfce4-volumed-pulse &"; }
          { command = "nm-applet &"; }
          { command = "${pkgs.caffeine-ng}/bin/caffeine &"; }
          { command = "languagetool-http-server --allow-origin \"*\" &"; }
        ];
        floating.criteria = [
          { window_role = "alert"; }
        ];
      };
    };
  };

  xdg.desktopEntries = {
    # Desktop entries for CoqIDE
    coq_8_20 = {
      name = "CoqIDE 8.20";
      exec = "${pkgs.coqPackages_8_20.coqide}/bin/coqide -coqtop ${pkgs.coq_8_20}/bin/coqidetop.opt";
    };
    # Desktop entry for launching VS Code with Foam notes
    # First moves the notes to today's branch (notes-day): only a conflict
    # needs attention, shown as a notification, and VSCodium opens anyway.
    # A day branch it keeps (commits only here) is shown too, less urgently.
    foam = {
      name = "Foam";
      exec = toString (
        pkgs.writeShellScript "foam" ''
          if out=$(${notes-tools}/bin/notes-day ${notesDir} 2>"$XDG_RUNTIME_DIR/notes-day.err"); then
            kept=$(printf '%s\n' "$out" | ${pkgs.gnused}/bin/sed -n 's/^notes-day: \(kept .*\)/\1/p')
            [ -z "$kept" ] || ${pkgs.libnotify}/bin/notify-send "Notes: day branch kept" "$kept"
          else
            ${pkgs.libnotify}/bin/notify-send --urgency=critical "Notes: not on today's branch" \
              "$(cat "$XDG_RUNTIME_DIR/notes-day.err")"
          fi
          exec ${config.programs.vscodium.package}/bin/codium ${notesDir}
        ''
      );
    };
  };

  xdg.mimeApps = {
    enable = true;
    defaultApplications = {
      "application/x-extension-htm" = "firefox.desktop";
      "application/x-extension-html" = "firefox.desktop";
      "application/x-extension-shtml" = "firefox.desktop";
      "application/x-extension-xht" = "firefox.desktop";
      "application/x-extension-xhtml" = "firefox.desktop";
      "application/xhtml+xml" = "firefox.desktop";
      "message/rfc822" = "thunderbird.desktop";
      "text/html" = "firefox.desktop";
      "x-scheme-handler/chrome" = "firefox.desktop";
      "x-scheme-handler/http" = "firefox.desktop";
      "x-scheme-handler/https" = "firefox.desktop";
      "x-scheme-handler/mailto" = "thunderbird.desktop";
      # Links to an email by its Message-ID (RFC 2392), as on the assistant's dashboard.
      "x-scheme-handler/mid" = "thunderbird.desktop";
      "x-scheme-handler/net.thunderbird" = "thunderbird.desktop";
    };
  };

  # Bookmarks for the file manager
  gtk = {
    enable = true;
    gtk3.bookmarks = [
      "file://${config.home.homeDirectory}/git"
      "file://${config.home.homeDirectory}/git/work"
      "file://${config.home.homeDirectory}/git/research"
      "file:///tmp"
    ];
  };

  xresources.properties = {
    # Dracula Xresources palette (for Emacs and urxvt)
    "*.foreground" = "#F8F8F2";
    "*.background" = "#282A36";
    "*.color0" = "#000000";
    "*.color8" = "#4D4D4D";
    "*.color1" = "#FF5555";
    "*.color9" = "#FF6E67";
    "*.color2" = "#50FA7B";
    "*.color10" = "#5AF78E";
    "*.color3" = "#F1FA8C";
    "*.color11" = "#F4F99D";
    "*.color4" = "#BD93F9";
    "*.color12" = "#CAA9FA";
    "*.color5" = "#FF79C6";
    "*.color13" = "#FF92D0";
    "*.color6" = "#8BE9FD";
    "*.color14" = "#9AEDFE";
    "*.color7" = "#BFBFBF";
    "*.color15" = "#E6E6E6";
  };

  manual.manpages.enable = false;

  home = {
    sessionVariables = {
      # Setting this, even to the default ~/.claude, makes Claude Code store
      # its global state in ~/.claude/.claude.json instead of ~/.claude.json,
      # i.e., inside the persisted directory (a single-file bind mount could
      # be at odds with its atomic rename-on-save)
      CLAUDE_CONFIG_DIR = config.programs.claude-code.configDir;
      EDITOR = "emacs";
      SUDO_ASKPASS = "${pkgs.writeShellScriptBin "askpass" ''
        #!${pkgs.runtimeShell}
        exec ${pkgs.pass}/bin/pass "tech/''${HOSTNAME%-theo}/rootpass"
      ''}/bin/askpass";
    };

    file.".background-image".source =
      pkgs.nixos-artwork.wallpapers.simple-dark-gray-bottom.gnomeFilePath;
    # The following option cannot be set through programs.emacs.extraConfig
    file.".emacs".text = ''
      ;;; -*- lexical-binding: t -*-
      (setq inhibit-startup-screen t)
    '';

    # Disable unicode bindings in CoqIDE, workaround for coq/coq#14856
    file.".config/coq/coqiderc".text = ''
      unicode_binding = "false"
    '';
    # Enable Dune cache and limit the number of jobs it can spawn
    file.".config/dune/config".text = ''
      (lang dune 2.1)
      (cache enabled)
      (jobs 4)
    '';
    # Avoid getting a warning about the directory not existing
    file.".config/matplotlib/matplotlibrc".text = "";

    # Scripts
    file."move_to_sd_card.sh".source = pkgs.writeShellScript "move_to_sd_card" ''
      export PATH="${pkgs.android-tools}/bin:$PATH"

      ${builtins.readFile ./scripts/move_to_sd_card.sh}
    '';

    # Packages to be installed in the user environment.
    packages =
      (with pkgs; [

        # Utilities
        notes-tools # Defined above, not from pkgs
        pass
        scrot
        pdfpc
        jq
        httpie
        arandr

        # Desktop packages
        dmenu
        thunar
        ristretto
        networkmanagerapplet
        xfce4-notifyd
        languagetool

        # Applications
        chromium
        pinned-zotero # see flake.nix

        # Development (stable packages)
        gnumake
        imagemagick
        mustache-go
        pandoc
        texliveFull
        inotify-tools # Useful for dune build --watch in particular
        nixfmt

      ])
      ++ (with unstable; [

        # Applications (unstable packages)
        signal-desktop
        telegram-desktop

        # Development (unstable packages)
        opam
        elmPackages.elm # needed by elm-land vscode extension
        elmPackages.elm-format
        elmPackages.elm-review
        typst
        typstyle

      ])
      ++ [

        # Non-free applications and development tools
        unfree-unstable.elmPackages.lamdera
        unfree-stable.zoom-us

      ];

    # This value determines the home Manager release that your
    # configuration is compatible with. This helps avoid breakage
    # when a new home Manager release introduces backwards
    # incompatible changes.
    #
    # You can update home Manager without changing this value. See
    # the home Manager release notes for a list of state version
    # changes in each release.
    inherit stateVersion;
  };

  # Let home Manager install and manage itself.
  programs.home-manager.enable = true;
}
