final: prev: {
  # Drop this override once nixpkgs packages SeaDrive with FUSE 3.
  seadrive-fuse =
    (prev.seadrive-fuse.override { fuse = final.fuse3; }).overrideAttrs
      (old: {
        patches = (old.patches or [ ]) ++ [
          # https://github.com/haiwen/seadrive-fuse/pull/30
          (final.fetchurl {
            url = "https://github.com/paolostivanin/seadrive-fuse/commit/3f51f134bc574ea04d02471740ab0cad2ff38ace.patch";
            hash = "sha256-lmDl6XDVaL5Vy7SGhEYpDEwI2aX/4M5WXJhONuNZ9lU=";
          })
        ];
        nativeBuildInputs = final.lib.remove final.fuse3 old.nativeBuildInputs;
        buildInputs = old.buildInputs ++ [ final.fuse3 ];
        meta = old.meta // {
          broken = false;
        };
      });

  seadrive-gui = prev.seadrive-gui.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      # Match the wrapped binary in the single-instance check so a second
      # GUI launch cannot kill and restart the first instance's daemon.
      substituteInPlace src/main.cpp --replace-fail \
        'const char *appName = "seadrive-gui";' \
        'const char *appName = ".seadrive-gui-wrapped";'

      substituteInPlace src/daemon-mgr.cpp src/seadrive-gui.cpp --replace-fail \
        'QProcess::execute("fusermount",' \
        'QProcess::execute("fusermount3",'
    '';
  });
}
