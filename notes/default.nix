# notes-git-shell, the forced command of the laptops' SSH keys on
# dell-precision (notes/laptop-keys.nix). The other notes tools (notes-sync,
# notes-watch, notes-day, notes-merge) and the night's work on the day
# branches are the assistant's (its flake's notes-tools package and
# services.assistant.notes.night).
{
  runCommand,
  makeWrapper,
  python3,
  git,
  lib,
}:

runCommand "notes-git-shell"
  {
    nativeBuildInputs = [ makeWrapper ];
    meta.mainProgram = "notes-git-shell";
  }
  ''
    install -D -m 755 ${./notes-git-shell} $out/bin/notes-git-shell
    substituteInPlace $out/bin/notes-git-shell \
      --replace-fail '#!/usr/bin/env python3' '#!${python3}/bin/python3'
    wrapProgram $out/bin/notes-git-shell --prefix PATH : ${lib.makeBinPath [ git ]}
  ''
