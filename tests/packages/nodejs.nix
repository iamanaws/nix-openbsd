{ nodejs, runCommand }:
runCommand "openbsd-nodejs-runtime"
  {
    nativeBuildInputs = [ nodejs ];
    requiredSystemFeatures = [ "openbsd-wxneeded" ];
  }
  ''
    node ${./nodejs.mjs}
    touch "$out"
  ''
