# Tools of the notes repository: commit at save and sync (notes-sync, run by
# notes-watch), day branches (notes-day, notes-night), merge driver
# (notes-merge), suggestions (notes-review), and the forced command of the
# laptops' SSH keys (notes-git-shell). Tests: passthru.tests.
{
  lib,
  stdenvNoCC,
  makeWrapper,
  runCommand,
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
  scripts = [
    "notes-day"
    "notes-git-shell"
    "notes-merge"
    "notes-night"
    "notes-review"
    "notes-sync"
    "notes-watch"
  ];
  notes-tools = stdenvNoCC.mkDerivation {
    pname = "notes-tools";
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
        wrapProgram $f --prefix PATH : ${
          lib.makeBinPath [
            git
            openssh
            coreutils
            util-linux
            inotify-tools
            libnotify
          ]
        }:$out/bin
      done
    '';
    passthru.tests.notes-tools =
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
          for s in ${lib.concatStringsSep " " scripts}; do ln -s ${notes-tools}/bin/$s $s; done
          export HOME=$TMPDIR
          pytest -q -p no:cacheprovider test_notes.py
          touch $out
        '';
    meta.mainProgram = "notes-sync";
  };
in
notes-tools
