{
  config,
  lib,
  pkgs,
  modulesPath,
  unfree-stable,
  llamaLargeModel,
  ...
}:

let
  # `services.llama-cpp` only supports a single instance (hardcoded to
  # `systemd.services.llama-cpp`), so a second model can't be added by
  # just setting more options on it. Evaluating the real upstream module in
  # an isolated, throwaway NixOS system (unrelated to this host's own
  # `config`) reuses all of its systemd hardening/ExecStart-building logic
  # per instance instead of copying it by hand; referencing this host's own
  # `config.systemd.services.*` from here instead triggers "infinite
  # recursion" (self-referential fixed point).
  mkLlamaCppUnit =
    settings:
    let
      unit =
        (import (pkgs.path + "/nixos/lib/eval-config.nix") {
          inherit pkgs;
          system = null; # reuse the real `pkgs` above instead of building a new one
          modules = [
            {
              services.llama-cpp = {
                enable = true;
                package = unfree-stable.llama-cpp.override { cudaSupport = true; };
              }
              // settings;
            }
            {
              system.stateVersion = "26.05";
              fileSystems."/" = {
                device = "none";
                fsType = "tmpfs";
              };
              boot.loader.grub.enable = false;
            }
          ];
        }).config.systemd.services.llama-cpp;
    in
    # Only reuse the specific fields the module actually sets (description,
    # after, wantedBy, serviceConfig): its submodule's resolved `config` has
    # every other systemd.service option pre-populated too (many as
    # "accessed but has no value defined" thunks for options with no real
    # default, e.g. startLimitIntervalSec), and re-assigning that whole
    # attrset as a single definition for a new unit confuses systemd.nix's
    # `isDefined` checks on the real config.
    {
      inherit (unit)
        description
        after
        wantedBy
        serviceConfig
        ;
    };

  # The module's `DynamicUser = true` is unconditional and offers no
  # `user`/`group` option to opt out with, which Impermanence can't handle:
  # with a dynamic user, systemd tries to migrate e.g. /var/cache/llama-cpp
  # to /var/cache/private/llama-cpp, which fails with EBUSY on the
  # Impermanence bind mount.
  mkLlamaCppServer =
    settings:
    let
      unit = mkLlamaCppUnit settings;
    in
    unit
    // {
      serviceConfig = unit.serviceConfig // {
        DynamicUser = false;
        User = "llama-cpp";
        Group = "llama-cpp";
      };
    };
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot = {
    initrd = {
      # As reported by `nixos-generate-config --show-hardware-config` on this machine.
      # "vmd" is required because Intel RST / VMD is enabled in the BIOS.
      availableKernelModules = [
        "xhci_pci"
        "thunderbolt"
        "vmd"
        "nvme"
        "rtsx_pci_sdmmc"
      ];
      # UUID of the LUKS partition itself (the "luks" partition below),
      # e.g. from `blkid /dev/disk/by-partlabel/luks`.
      luks.devices."cryptroot".device = "/dev/disk/by-uuid/3a0180c1-7482-4d9d-87df-f1f12a936b3d";
    };
    kernelModules = [ "kvm-intel" ];
    # Single LVM volume group "vg" inside the LUKS container holds both
    # the "swap" and "persist" logical volumes (one passphrase prompt).
    resumeDevice = "/dev/vg/swap";
  };

  fileSystems."/" = {
    device = "none";
    fsType = "tmpfs";
    options = [
      "size=3G"
      "mode=755"
    ];
  };

  fileSystems."/home" = {
    device = "none";
    fsType = "tmpfs";
    options = [
      "size=6G"
      "mode=777"
    ];
    neededForBoot = true; # needed so that user home creation works and also for Impermanence
  };

  fileSystems."/persist" = {
    device = "/dev/vg/persist";
    fsType = "ext4";
    neededForBoot = true;
  };

  fileSystems."/boot" = {
    # UUID of the EFI System Partition, e.g. from `blkid /dev/disk/by-partlabel/ESP`.
    device = "/dev/disk/by-uuid/73DB-DD17";
    fsType = "vfat";
  };

  swapDevices = [
    { device = "/dev/vg/swap"; }
  ];

  # This file cannot be persisted with Impermanence because it would be mounted too late
  environment.etc."shadow".source = "/persist/etc/shadow";

  # Related to the use of the Home Manager Impermanence module
  programs.fuse.userAllowOther = true;

  powerManagement.cpuFreqGovernor = lib.mkDefault "powersave";

  #  Without the settings below, logind's defaults only suspend to RAM.
  # `HandleLidSwitchDocked` is deliberately left at its default ("ignore"):
  # the "docked" autorandr profile below turns the laptop panel off, which
  # means the lid is normally closed while an external monitor is connected.
  # "suspend-then-hibernate" suspends to RAM first and only hibernates later,
  # so the usual lid open/close cycle stays instant and we avoid the full
  # firmware/bootloader/LUKS resume path except when the machine has been
  # left closed for a while.
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend-then-hibernate";
    HandleLidSwitchExternalPower = "suspend-then-hibernate";
    # Direct hibernation supported with the sleep key.
    HandleSuspendKey = "hibernate";
  };

  systemd.sleep.settings.Sleep = {
    HibernateDelaySec = "1h";
    # Only start the countdown once the machine is unplugged: while docked on
    # AC it just stays suspended.
    HibernateOnACPower = false;
  };

  nix.settings.max-jobs = lib.mkDefault 4;

  # The system `pkgs` is deliberately free-only (see flake.nix); the NVIDIA
  # driver itself is unfree, so it needs a narrow exception here rather than
  # a blanket allowUnfree.
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "nvidia-x11"
      "nvidia-settings"
      "nvidia-kernel-modules"
    ];

  # Binary cache for CUDA/unfree packages: cache.nixos.org does not build these,
  # so without this substituter everything would compile locally.
  nix.settings.substituters = [ "https://cache.nixos-cuda.org" ];
  nix.settings.trusted-public-keys = [
    "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
  ];

  # Hybrid graphics: Intel iGPU (PRIME output) + NVIDIA RTX A3000 Mobile (offload,
  # used for CUDA inference workloads).
  services.xserver.videoDrivers = [ "nvidia" ];

  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  hardware.nvidia = {
    # Proprietary driver preferred over the open kernel module for better
    # inference/CUDA compatibility.
    open = false;
    modesetting.enable = true;
    powerManagement = {
      enable = true;
      finegrained = true;
    };
    prime = {
      offload = {
        enable = true;
        enableOffloadCmd = true;
      };
      intelBusId = "PCI:0:2:0";
      nvidiaBusId = "PCI:1:0:0";
    };
  };

  # The llama.cpp servers below (or their socket, for the on-demand one on
  # 8011) listen on all interfaces so that other tailnet devices can reach
  # them (see home-theo.nix). They have no
  # authentication of their own, so what keeps them private is the firewall:
  # their ports are opened on `tailscale0` only, never in
  # `networking.firewall.allowedTCPPorts` (this host sits on a public IP).
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    22
    8010
    8011
    8012
    8015 # Open WebUI (below)
  ];

  # llama.cpp server, used for FIM code completion (llama.vscode).
  systemd.services.llama-cpp = mkLlamaCppServer {
    host = "0.0.0.0";
    # 8012 is llama.vscode's own default port for a completion model.
    port = 8012;
    extraFlags = [
      "-hf"
      "bartowski/Qwen2.5-Coder-3B-GGUF:Q5_K_M"
      # llama.vscode's FIM requests (prefix/suffix + ring buffer chunks of
      # extra context) can exceed 8192 tokens.
      "--ctx-size"
      "16384"
      "-ngl"
      "99"
      "-fa"
      "on"
      # Chosen when a chat model shared the RTX A3000 Mobile's 6GB VRAM:
      # with `-ub 1024` and an f16 KV cache, this instance's compute buffer
      # allocation failed with "out of memory" (then llama-server
      # segfaulted) once the chat model was loaded. A 512 micro batch
      # roughly halves the compute buffer and a q8_0 KV cache halves the KV
      # cache, at a negligible cost in speed and quality.
      "-ub"
      "512"
      "-b"
      "1024"
      "-ctk"
      "q8_0"
      "-ctv"
      "q8_0"
      "--cache-reuse"
      "256"
    ];
  };

  # Second llama.cpp instance, for embeddings
  systemd.services.llama-cpp-embedding =
    lib.recursiveUpdate
      (mkLlamaCppServer {
        host = "0.0.0.0";
        # This instance runs on the CPU only (`-ngl 0` below, plus the GPU
        # hidden through `CUDA_VISIBLE_DEVICES`); it still uses the shared
        # CUDA-enabled package rather than a CPU-only build, to avoid
        # building/fetching a second llama-cpp package.
        port = 8010;
        extraFlags = [
          "-hf"
          "nomic-ai/nomic-embed-text-v1.5-GGUF"
          "--embedding"
          "-ngl"
          "0"
          "--ctx-size"
          "2048"
          "--ubatch-size"
          "2048"
        ];
      })
      {
        description = "llama.cpp HTTP server (embedding model)";
        serviceConfig = {
          StateDirectory = "llama-cpp-embedding";
          CacheDirectory = "llama-cpp-embedding";
          WorkingDirectory = "/var/lib/llama-cpp-embedding";
          Environment = [
            "LLAMA_CACHE=/var/cache/llama-cpp-embedding"
            # Even with `-ngl 0`, a visible GPU gets a CUDA context (~200MB
            # of VRAM) that the GPU models can't spare.
            "CUDA_VISIBLE_DEVICES="
          ];
        };
      };

  # Third llama.cpp instance, for large models, started on demand by the
  # units that need it. A 30B MoE model (3B active parameters) doesn't fit
  # in VRAM, so `--fit` (on by default) keeps part of its expert weights in
  # RAM, next to the FIM model.
  # It runs in router mode, to try other models without changing this
  # configuration: each request names its model, which the router loads
  # with the flags below. Besides the preset, it serves the models in its
  # download cache, which it scans when it starts. `llama-download` (below)
  # adds models to it; `/v1/models` lists their names.
  systemd.services.llama-cpp-large =
    lib.recursiveUpdate
      (mkLlamaCppServer {
        # Other devices go through the proxy below, so that using it starts it.
        host = "127.0.0.1";
        port = 8013;
        # The default model (defined in flake.nix), downloaded on first use.
        # Named like its entry in the cache, so that the two are merged
        # instead of listed twice.
        modelsPreset.${llamaLargeModel}.hf-repo = "unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF:UD-Q4_K_XL";
        extraFlags = [
          # Two models don't fit in memory at once: loading another one
          # unloads the previous one.
          "--models-max"
          "1"
          # The default margin of 1GB would be a large part of the VRAM left
          # by the FIM model.
          "--fit-target"
          "300"
          # A single slot, so that a request can use the whole context.
          "--parallel"
          "1"
          # Room for long prompts, such as RAG context or long documents.
          "--ctx-size"
          "32768"
          "-fa"
          "on"
          "-ctk"
          "q8_0"
          "-ctv"
          "q8_0"
          # The Web UI's MCP client reaches the notes-mail-search server
          # (below) through this proxy, so that it can stay on localhost.
          "--ui-mcp-proxy"
          "--ui-config-file"
          "${pkgs.writeText "llama-ui-config.json" (
            builtins.toJSON {
              mcpServers = builtins.toJSON [
                {
                  id = "notes-mail-search";
                  name = "Notes and emails";
                  url = "http://127.0.0.1:8014/mcp";
                  useProxy = true;
                  # Off by default: the local models are too small to make
                  # good use of it. Open WebUI (below) offers it to Albert.
                  enabled = false;
                  requestTimeoutSeconds = 120;
                }
              ];
            }
          )}"
        ];
      })
      {
        description = "llama.cpp HTTP server (large models, on demand)";
        wantedBy = [ ];
        unitConfig.StopWhenUnneeded = true;
        serviceConfig = {
          StateDirectory = "llama-cpp-large";
          CacheDirectory = "llama-cpp-large";
          WorkingDirectory = "/var/lib/llama-cpp-large";
          Environment = [ "LLAMA_CACHE=/var/cache/llama-cpp-large" ];
          Restart = "no";
          # The default model is ~18GB, memory-mapped: without protection, the
          # kernel would rather drop its pages (and read them again from
          # disk for every token) than swap out idle desktop applications.
          MemoryLow = "10G";
          Nice = 10;
        };
      };

  # Adds a model from Hugging Face to the router's cache, e.g.
  #   llama-download unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF --include '*UD-Q4_K_XL*'
  # The arguments are those of `hf download`. `--include` selects a single
  # quantization (with all its shards, often in a subdirectory), or the
  # whole repository is downloaded; `--dry-run` lists the files it selects.
  # The cache has the layout of Hugging Face's, which llama.cpp uses for its
  # own downloads too. The router names a model after its repository and the
  # last part of its file names (e.g. `…:Q4_K_XL` for `…-UD-Q4_K_XL.gguf`).
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "llama-download";
      text = ''
        # hf's own state, e.g. its (large) Xet chunk cache, needs persisted
        # storage too. In the cache, it doesn't disturb the router, which
        # only looks for GGUF files of the repositories.
        exec sudo -u llama-cpp env \
          HF_HUB_CACHE=/var/cache/llama-cpp-large \
          HF_HOME=/var/cache/llama-cpp-large/.huggingface \
          ${pkgs.python3Packages.huggingface-hub}/bin/hf download "$@"
      '';
    })
  ];

  # On-demand access to the large models from the tailnet (including the
  # router's web UI, which offers a choice of model): the first connection
  # starts the proxy, hence the server, and the proxy exits when idle, which
  # stops the server and frees its memory.
  systemd.sockets.llama-cpp-large-proxy = {
    description = "Socket of the on-demand large llama.cpp models";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "8011" ];
  };
  systemd.services.llama-cpp-large-proxy = {
    description = "Proxy to the on-demand large llama.cpp models";
    bindsTo = [ "llama-cpp-large.service" ];
    after = [ "llama-cpp-large.service" ];
    serviceConfig = {
      # Hold the first request while the router starts, instead of failing
      # it. The router itself then holds requests while it loads (or first
      # downloads) their model.
      ExecStartPre = pkgs.writeShellScript "wait-for-llama-cpp-large" ''
        until ${pkgs.curl}/bin/curl --silent --fail --output /dev/null http://127.0.0.1:8013/health; do
          sleep 2
        done
      '';
      ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=30min 127.0.0.1:8013";
      DynamicUser = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  # Every Monday night, draft a review of the previous week's daily notes
  # in ~/git/notes/review/, synced through git since the notes are written
  # on several machines. The script lives in the (private) notes repository,
  # so that it changes with them, and runs from there.
  # By default Thunderbird only keeps INBOX up to date, but the review counts
  # emails in all folders from its local indexes.
  home-manager.users.theo.programs.thunderbird.settings."mail.server.default.check_all_folders_for_new" =
    true;
  systemd.timers.weekly-review = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "Mon *-*-* 02:00:00";
  };
  systemd.services.weekly-review =
    let
      home = config.users.users.theo.home;
      notesDir = "${home}/git/notes";
    in
    {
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
      # This must work while the user's SSH key is locked, hence a
      # passphrase-less deploy key, created by hand: GitHub limits it to the
      # notes repository.
      environment.GIT_SSH_COMMAND = "ssh -F /dev/null -i ${home}/.ssh/notes-deploy-key -o IdentitiesOnly=yes -o BatchMode=yes";
      serviceConfig = {
        Type = "oneshot";
        User = "theo";
        WorkingDirectory = notesDir;
        # Before the script, so that the latest version of it runs.
        ExecStartPre = "${pkgs.git}/bin/git pull --quiet --ff-only";
        ExecStart = "${pkgs.python3}/bin/python3 -I -B ${notesDir}/.weekly-review/weekly-review.py --notes-dir ${notesDir} --endpoint http://127.0.0.1:8013 --model ${llamaLargeModel}";
        ProtectSystem = "strict";
        ReadWritePaths = [ notesDir ];
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };

  # Read-only search of the notes and of Thunderbird's local mail folders,
  # as tools (MCP) for the chat model's Web UI. Its keyword index is in the
  # (impermanent) cache: after a reboot, it is rebuilt from scratch, which
  # takes about a minute. Thunderbird must run here to keep the mail
  # current. The notes are written on several machines: they are pulled
  # (fast-forward only) before each refresh, like for the weekly review.
  systemd.services.notes-mail-search =
    let
      home = config.users.users.theo.home;
      # The script uses the MCP SDK 1.x API (FastMCP), renamed in 2.x.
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
      # The same deploy key as the weekly review, usable without the user.
      environment.GIT_SSH_COMMAND = "ssh -F /dev/null -i ${home}/.ssh/notes-deploy-key -o IdentitiesOnly=yes -o BatchMode=yes";
      serviceConfig = {
        User = "theo";
        ExecStart = lib.escapeShellArgs [
          "${python}/bin/python3"
          "-I"
          "-B"
          # Copied alone, so that other changes to the repository don't
          # restart the service.
          (builtins.path {
            path = ./scripts/notes-mail-search.py;
            name = "notes-mail-search.py";
          })
          "serve"
          "--notes-dir"
          "${home}/git/notes"
          "--pull-notes"
          "--thunderbird-dir"
          "${home}/.thunderbird"
          "--db"
          "/var/cache/notes-mail-search/index.sqlite"
          "--port"
          "8014"
          # The Web UI's origin, as forwarded by llama-server's MCP proxy.
          "--allowed-origin"
          "http://dell-precision-theo:8011"
          "--allowed-origin"
          "http://127.0.0.2:8011"
          "--allowed-origin"
          "http://localhost:8011"
        ];
        CacheDirectory = "notes-mail-search";
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        ReadWritePaths = [ "${home}/git/notes" ];
        PrivateTmp = true;
        NoNewPrivileges = true;
        Nice = 10;
        IOSchedulingClass = "idle";
        Restart = "on-failure";
      };
    };

  # Chat Web UI for both the local models and external ones (Albert API and
  # RAGaRenn, both OpenAI-compatible). The connections and tools are set
  # here, not from the admin UI: `ENABLE_PERSISTENT_CONFIG = "False"` makes
  # the environment win over the settings saved in its database. The
  # per-model settings are still saved there, and the notes and emails
  # tool must be made a default of Albert's models from the admin UI
  # (Admin Panel > Settings > Models > <model> > Tools). Albert keeps no
  # data; it is unclear for RAGaRenn, which must not get this tool.
  # Listing the models wakes the on-demand router (but loads no model).
  # The API keys are in /persist/etc/open-webui.env (root-only), as
  #   OPENAI_API_KEYS=none;<Albert API key>;<RAGaRenn API key>
  # in the order of `OPENAI_API_BASE_URLS`.
  services.open-webui = {
    enable = true;
    package = unfree-stable.open-webui;
    # Reached from the tailnet only, like the llama.cpp servers (see the
    # firewall above), hence also no login (`WEBUI_AUTH`).
    host = "0.0.0.0";
    port = 8015;
    environmentFile = "/persist/etc/open-webui.env";
    environment = {
      SCARF_NO_ANALYTICS = "True";
      DO_NOT_TRACK = "True";
      ANONYMIZED_TELEMETRY = "False";
      WEBUI_URL = "http://dell-precision-theo:8015";
      WEBUI_AUTH = "False";
      ENABLE_PERSISTENT_CONFIG = "False";
      ENABLE_OLLAMA_API = "False";
      OPENAI_API_BASE_URLS = lib.concatStringsSep ";" [
        "http://127.0.0.1:8011/v1"
        "https://albert.api.etalab.gouv.fr/v1"
        "https://sso-chat.ragarenn.univ-rennes.fr/api"
      ];
      # Prefixes tell the external models apart in the model list.
      OPENAI_API_CONFIGS = builtins.toJSON {
        "1".prefix_id = "albert";
        "2".prefix_id = "ragarenn";
      };
      TOOL_SERVER_CONNECTIONS = builtins.toJSON [
        {
          type = "mcp";
          url = "http://127.0.0.1:8014/mcp";
          path = "";
          auth_type = "none";
          key = "";
          config.enable = true;
          info = {
            id = "notes-mail-search";
            name = "Notes and emails";
          };
        }
      ];
      # Document embeddings from the llama.cpp embedding server, instead
      # of a model downloaded by Open WebUI itself.
      RAG_EMBEDDING_ENGINE = "openai";
      RAG_OPENAI_API_BASE_URL = "http://127.0.0.1:8010/v1";
      RAG_OPENAI_API_KEY = "none";
      RAG_EMBEDDING_MODEL = "nomic-embed-text-v1.5";
    };
  };
  # Same reason as for the llama.cpp servers (see `mkLlamaCppServer`).
  systemd.services.open-webui.serviceConfig = {
    DynamicUser = lib.mkForce false;
    User = "open-webui";
    Group = "open-webui";
  };
  users.users.open-webui = {
    isSystemUser = true;
    group = "open-webui";
  };
  users.groups.open-webui = { };

  users.users.llama-cpp = {
    isSystemUser = true;
    group = "llama-cpp";
  };
  users.groups.llama-cpp = { };

  environment.persistence."/persist".directories = [
    {
      directory = "/var/cache/llama-cpp";
      user = "llama-cpp";
      group = "llama-cpp";
      mode = "0755";
    }
    {
      directory = "/var/cache/llama-cpp-large";
      user = "llama-cpp";
      group = "llama-cpp";
      mode = "0755";
    }
    {
      directory = "/var/cache/llama-cpp-embedding";
      user = "llama-cpp";
      group = "llama-cpp";
      mode = "0755";
    }
    {
      # Chats, per-model settings, uploaded documents and the secret key.
      directory = "/var/lib/open-webui";
      user = "open-webui";
      group = "open-webui";
      mode = "0700";
    }
  ];

  # Manage display with autorandr. "docked" is the same DELL P2722H used at
  # work on telecom-laptop-theo, connected here via USB-C; the laptop panel
  # is turned off when it's plugged in, matching that other host's behavior.
  services.autorandr = {
    enable = true;
    profiles =
      let
        fingerprint = {
          eDP-1 = "00ffffffffffff0006afed2300000000001b010495221378026e8593585892281e505400000001010101010101010101010101010101783780b470382e406c30aa0058c21000001a602c80b470382e406c30aa0058c21000001a000000fe004b314d5039804231353648414e000000000000410296001100000a010a20200074";
          DP-2-1 = "00ffffffffffff0010ac4042424d34412d200104a53c22783ac525aa534f9d25105054a54b00714f8180a9c0d1c081c081cf01010101023a801871382d40582c450056502100001e000000ff0039464c505a4e330a2020202020000000fc0044454c4c205032373232480a20000000fd00384c1e5311010a2020202020200000";
        };
        docked-config = {
          eDP-1.enable = false;
          DP-2-1 = {
            enable = true;
            primary = true;
            mode = "1920x1080";
          };
        };
      in
      {
        "default" = {
          fingerprint = {
            inherit (fingerprint) eDP-1;
          };
          config.eDP-1 = {
            enable = true;
            primary = true;
            mode = "1920x1080";
          };
        };
        # autorandr's profile matching requires an *exact* match of every
        # currently EDID-visible output, so a single fingerprint can't cover
        # both "docked, lid open" (eDP-1 still visible) and "docked, lid
        # closed" (eDP-1 no longer visible, see below): two profiles sharing
        # the same `docked-config` are needed, as in telecom-laptop-theo.
        "docked" = {
          inherit fingerprint;
          config = docked-config;
        };
        "docked-lid-closed" = {
          # Only DP-2-1, not eDP-1: autorandr treats the internal display as
          # disconnected whenever the lid is closed (regardless of what
          # xrandr itself reports), which is the normal state while docked
          # with the lid shut.
          fingerprint = {
            inherit (fingerprint) DP-2-1;
          };
          config = docked-config;
        };
      };
  };

  services.xserver.displayManager.sessionCommands = ''
    autorandr --change
  '';

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    # / is a tmpfs: without this, a new host key would be generated at every
    # boot, and clients would get a host-key-changed warning after each reboot.
    hostKeys = [
      {
        path = "/persist/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
  };
  users.users.theo.openssh.authorizedKeys.keyFiles = [
    (builtins.fetchurl {
      url = "https://github.com/Zimmi48.keys";
      sha256 = "0k0pcbkzviripcmh93wfz8m12060c884cmpbh1gssyqs1f3pz63s";
    })
  ];
}
