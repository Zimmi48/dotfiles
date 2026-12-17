# Tools of the notes repository, for every machine: commit at save and sync
# (notes-sync, run by notes-watch), day branches (notes-day), merge driver
# (notes-merge), suggestions (notes-review), and the forced command of the
# laptops' SSH keys (notes-git-shell).
# passthru.night: notes-night, the night run on dell-precision only, which
# squashes the day branches and creates the daily note (foam-cli).
# Tests of both: passthru.tests.
{
  lib,
  stdenvNoCC,
  makeWrapper,
  runCommand,
  callPackage,
  bash,
  python3,
  git,
  openssh,
  coreutils,
  util-linux,
  inotify-tools,
  libnotify,
}:

let
  foam-cli = callPackage ./foam-cli { };
  wrapped =
    {
      pname,
      scripts,
      path,
    }:
    stdenvNoCC.mkDerivation {
      inherit pname;
      version = "1";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions (map (s: ./${s}) scripts);
      };
      nativeBuildInputs = [ makeWrapper ];
      buildInputs = [
        bash
        python3
      ];
      installPhase = ''
        install -D -m 755 -t $out/bin ${lib.concatStringsSep " " scripts}
        patchShebangs $out/bin
        for f in $out/bin/*; do
          wrapProgram $f --prefix PATH : ${lib.makeBinPath path}:$out/bin
        done
      '';
    };
  tools = [
    "notes-day"
    "notes-git-shell"
    "notes-merge"
    "notes-review"
    "notes-sync"
    "notes-watch"
  ];
  notes-tools = wrapped {
    pname = "notes-tools";
    scripts = tools;
    path = [
      git
      openssh
      coreutils
      util-linux
      inotify-tools
      libnotify
    ];
  };
  night = wrapped {
    pname = "notes-night";
    scripts = [ "notes-night" ];
    path = [
      notes-tools
      git
      openssh
      foam-cli
    ];
  };
in
notes-tools.overrideAttrs {
  passthru = {
    inherit night foam-cli;
    tests.notes-tools =
      runCommand "notes-tools-tests"
        {
          nativeBuildInputs = [
            (python3.withPackages (p: [ p.pytest ]))
            git
            util-linux
          ];
        }
        ''
          cp ${./test_notes.py} test_notes.py
          for s in ${lib.concatStringsSep " " tools}; do ln -s ${notes-tools}/bin/$s $s; done
          ln -s ${night}/bin/notes-night notes-night
          export HOME=$TMPDIR
          pytest -q -p no:cacheprovider test_notes.py
          touch $out
        '';
  };
  meta.mainProgram = "notes-sync";
}
