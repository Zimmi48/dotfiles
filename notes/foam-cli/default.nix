# Foam's command-line tool, from its npm release (not in nixpkgs). The
# release contains the built `out/`; only its runtime dependencies are
# installed. package-lock.json was generated from the release's
# package.json (copied here) without its devDependencies and scripts,
# which name packages of Foam's monorepo that npm cannot resolve:
#   npm install --package-lock-only --omit=dev --ignore-scripts
{
  lib,
  buildNpmPackage,
  fetchurl,
  makeWrapper,
}:

buildNpmPackage rec {
  pname = "foam-cli";
  version = "0.48.2";

  src = fetchurl {
    url = "https://registry.npmjs.org/foam-cli/-/foam-cli-${version}.tgz";
    hash = "sha256-tFQoXqV9klzeBBxPQflz7Qez7k0Tr7gb+eeE5dRr/wE=";
  };
  sourceRoot = "package";

  nativeBuildInputs = [
    makeWrapper
  ];
  postPatch = ''
    cp ${./package.json} package.json
    cp ${./package-lock.json} package-lock.json
  '';
  npmDepsHash = "sha256-80RjDh6HN96DOxECTOG+x9oHMct+5Ou2r563PytdAGE=";
  dontNpmBuild = true;
  npmInstallFlags = [ "--omit=dev" ];

  # Anonymous usage statistics are otherwise sent.
  postFixup = ''
    wrapProgram $out/bin/foam --set-default FOAM_TELEMETRY 0
  '';

  meta = {
    description = "Command-line tool of Foam, the note-taking system for VS Code";
    homepage = "https://github.com/foambubble/foam";
    license = lib.licenses.mit;
    mainProgram = "foam";
  };
}
