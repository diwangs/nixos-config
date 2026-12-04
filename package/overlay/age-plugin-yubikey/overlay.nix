final: prev:
let
  version = "0.6.0";
  src = final.fetchFromGitHub {
    owner = "str4d";
    repo = "age-plugin-yubikey";
    tag = "v${version}";
    hash = "sha256-BLiwOLXYR8cXV0RwB/mgGeYubAi3vwvvkHpnZz2FayY=";
  };
in
{
  age-plugin-yubikey = prev.age-plugin-yubikey.overrideAttrs (old: {
    inherit version src;

    cargoDeps = final.rustPlatform.fetchCargoVendor {
      inherit (old) pname;
      inherit version src;
      hash = "sha256-vtamtRysiB22GA40gaeScQiElH9+VZcSa97CjTodhHA=";
    };
  });
}
