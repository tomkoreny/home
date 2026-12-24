# A Home Manager activation step for macOS that makes LaunchServices open the
# current store copy of an app.
#
# macOS starts an app that is asked for by its bundle ID (Raycast asks so) from
# the copy LaunchServices prefers, and LaunchServices keeps every store copy it
# has seen for as long as the path exists. After the Herdr app's update to
# 0.1.18 it preferred 0.1.17, so each restart from Raycast brought the old app
# back (November 2026); the Dock and the trampoline name the store path and
# were right. So the copies of other versions are taken out of its database and
# this one is put in. That database is a cache: the apps' files stay, a copy
# that is running keeps running, and a failure here never stops the activation.
# macOS registers Herdr 0.1.15 anew within seconds of every activation,
# wherever this step runs, and has ranked it last each time; 0.1.16 and 0.1.17
# stayed out.
#
# The step names no other step to come after: an edge to mac-app-util's
# trampolineApps pulled the trampolines ahead of linkGeneration, whose link to
# this generation's apps they are built from (they say only that they follow
# writeBoundary, and come after it by the order of their names).
{
  lib,
  package, # has the bundle under Applications/
  app, # the bundle's file name, "Herdr.app"
}:
lib.hm.dag.entryAfter [ "writeBoundary" ] ''
  lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  currentBundle=${package}/Applications/${app}
  if [[ -x "$lsregister" ]]; then
    for copy in /nix/store/*-${lib.getName package}-*/Applications/${app}; do
      [[ -d "$copy" && "$copy" != "$currentBundle" ]] || continue
      # It says "failed to scan" for a copy it doesn't hold, which is most of them most of the time.
      run "$lsregister" -u "$copy" > /dev/null 2>&1 || true
    done
    run "$lsregister" -f "$currentBundle" || true
  fi
''
