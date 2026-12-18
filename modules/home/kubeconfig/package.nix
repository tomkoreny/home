{
  lib,
  writeTextFile,
  python3,
  bitwarden-cli,
  jq,
  kubectl,
}:
writeTextFile {
  name = "tmobile-auth";
  destination = "/bin/tmobile-auth";
  executable = true;
  text = builtins.replaceStrings
    [ "#!/usr/bin/env python3" "@bw@" "@jq@" "@kubectl@" ]
    [ "#!${lib.getExe python3} -I" "${bitwarden-cli}/bin/bw" "${lib.getExe jq}" "${kubectl}/bin/kubectl" ]
    (builtins.readFile ./tmobile-auth.py);
}
