{
  lib,
  writeTextFile,
  python3,
  bitwarden-cli,
  kubectl,
}:
writeTextFile {
  name = "tmobile-auth";
  destination = "/bin/tmobile-auth";
  executable = true;
  text = builtins.replaceStrings
    [ "#!/usr/bin/env python3" "@bw@" "@kubectl@" ]
    [ "#!${lib.getExe python3} -I" "${bitwarden-cli}/bin/bw" "${kubectl}/bin/kubectl" ]
    (builtins.readFile ./tmobile-auth.py);
}
