#!/usr/bin/env nu

use app_registration.nu [BUILD_ROOT checked bundle-id unregister-builds register-installed-app]

def check-bundle [app: path] {
    if ($app | path type) == "symlink" {
        error make {msg: $"Refusing to replace or install a symbolic link: ($app)"}
    }
    if (bundle-id $app) != "local.gustty.release" {
        error make {msg: $"Expected a Gustty release bundle at ($app)"}
    }
}

def check-stopped [] {
    # AppKit checks all copies of this identity, without System Events automation.
    let count = (checked /usr/bin/osascript -l JavaScript -e
        'ObjC.import("AppKit"); $.NSRunningApplication.runningApplicationsWithBundleIdentifier("local.gustty.release").count;'
        | str trim | into int)
    if $count != 0 {
        error make {msg: "Quit Gustty before installing. Your current installation has not been replaced."}
    }
}

def publish-bundle [source: path, destination: path, replacing: bool] {
    # Both paths are on the same volume. Swap an upgrade atomically so killing
    # the installer cannot leave the installed path missing. Fresh installs
    # use an exclusive rename so a newly occupied destination is not replaced.
    checked /usr/bin/osascript -l JavaScript -e '
        ObjC.bindFunction("renamex_np", ["int", ["char *", "char *", "unsigned int"]]);
        ObjC.bindFunction("__error", ["int *", []]);
        ObjC.bindFunction("strerror", ["char *", ["int"]]);
        function run(paths) {
            const flags = paths[2] === "true" ? 2 : 4; // RENAME_SWAP / RENAME_EXCL
            if ($.renamex_np(paths[0], paths[1], flags) !== 0) {
                throw Error("Atomic installation failed: " + $.strerror($.__error()[0]));
            }
        }
    ' "--" $source $destination ($replacing | into string) | ignore
}

export def install-app [source: path, destination: path] {
    check-bundle $source
    if ($source | path expand) == ($destination | path expand) {
        error make {msg: "The build and installation paths must be different."}
    }
    if ($destination | path exists --no-symlink) { check-bundle $destination }
    check-stopped
    mkdir ($destination | path dirname)
    let staging = (mktemp --directory --tmpdir-path ($destination | path dirname) ".gustty-install-XXXXXX")
    let staged = ($staging | path join Gustty.app)
    let failure = try {
        # Copy afresh so resources removed by newer builds do not linger.
        checked /usr/bin/ditto $source $staged | ignore
        checked /usr/bin/codesign --verify --deep --strict $staged | ignore
        check-stopped
        let replacing = ($destination | path exists --no-symlink)
        if $replacing { check-bundle $destination }
        publish-bundle $staged $destination $replacing
        null
    } catch {|err| $err.msg }
    # After a successful swap the staging directory contains the old bundle.
    # A cleanup error must not report the completed installation as a failure.
    try { rm --recursive --force $staging } catch {|err|
        print -e $"Could not remove installation staging directory ($staging): ($err.msg)"
    }
    if $failure != null { error make {msg: $failure} }
}

# Install a ReleaseLocal build for Finder and Spotlight launches.
def main [source: path] {
    let destination = ($env.HOME | path join Applications Gustty.app)
    try { install-app $source $destination } catch {|err|
        print -e $"Gustty installation failed: ($err.msg)"
        exit 1
    }
    print $"Installed: ($destination)"
    try { unregister-builds [$BUILD_ROOT] } catch {|err|
        print -e $"Could not clean build-app registrations: ($err.msg)"
    }
    register-installed-app $destination | ignore
    print "Launch Gustty from Spotlight or Finder. Spotlight indexing may take a moment."
}
