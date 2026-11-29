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

def move-bundle [source: path, destination: path] {
    # Move to this exact path. A shell `mv` can instead nest the bundle inside
    # an existing destination directory if another copy appears during install.
    checked /usr/bin/osascript -l JavaScript -e '
        ObjC.import("Foundation");
        function run(paths) {
            const error = Ref();
            if (!$.NSFileManager.defaultManager.moveItemAtPathToPathError(paths[0], paths[1], error)) {
                throw Error(ObjC.unwrap(error[0].localizedDescription));
            }
        }
    ' "--" $source $destination | ignore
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
    let previous = ($staging | path join Previous.app)
    let failure = try {
        # Copy afresh so resources removed by newer builds do not linger.
        checked /usr/bin/ditto $source $staged | ignore
        checked /usr/bin/codesign --verify --deep --strict $staged | ignore
        check-stopped
        if ($destination | path exists --no-symlink) { move-bundle $destination $previous }
        try {
            move-bundle $staged $destination
        } catch {|err|
            if ($previous | path exists) { move-bundle $previous $destination }
            error make {msg: $err.msg}
        }
        null
    } catch {|err| $err.msg }
    if $failure != null and ($previous | path exists) {
        # Retain the old bundle if rollback itself failed.
        print -e $"Previous installation retained at: ($previous)"
    } else {
        rm --recursive --force $staging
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
