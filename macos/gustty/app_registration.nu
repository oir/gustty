#!/usr/bin/env nu

# Keep app discovery focused on the installed copy, not generated builds.
export const BUILD_ROOT = path self ../build
const LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Capture native-tool failures so callers can retain the previous installation.
export def --wrapped checked [command: string, ...args: string] {
    let result = (run-external $command ...$args | complete)
    if $result.exit_code != 0 {
        error make {msg: $"($command) failed [($result.exit_code)]: ($result.stderr | str trim) ($result.stdout | str trim)"}
    }
    $result.stdout
}

export def bundle-id [app: path] {
    let plist = ($app | path join Contents Info.plist)
    if not ($plist | path exists) { error make {msg: $"Missing bundle metadata: ($plist)"} }
    checked /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" $plist | str trim
}

export def development-apps [roots: list<path>] {
    let installed = [
        ($env.HOME | path join Applications Gustty.app | path expand)
        ("/Applications/Gustty.app" | path expand)
    ]
    mut pending = $roots
    mut apps = []
    while not ($pending | is-empty) {
        let directory = ($pending | first)
        $pending = ($pending | skip 1)
        if ($directory | path type) != "dir" { continue }
        let entries = try { ls --all $directory | where type == dir } catch { [] }
        for entry in $entries {
            let app = $entry.name
            if not ($app | str ends-with ".app") {
                $pending = ($pending | append $app)
                continue
            }
            # Never descend into bundles or include their nested helpers.
            let resolved = ($app | path expand)
            if $resolved in $installed { continue }
            let identity = try { bundle-id $app } catch { "" }
            if ($identity | str starts-with "local.gustty.") {
                $apps = ($apps | append $resolved)
            }
        }
    }
    $apps | uniq | sort
}

def unregister-app [app: path] {
    let result = (run-external $LSREGISTER "-u" $app | complete)
    if $result.exit_code == 0 {
        true
    } else if ($result.stdout + $result.stderr) =~ ': -10814(?:\s|$)' {
        # kLSApplicationNotFoundErr: already absent, or unavailable here.
        false
    } else {
        error make {msg: $"Could not unregister ($app): ($result.stderr) ($result.stdout)"}
    }
}

export def unregister-builds [roots: list<path>] {
    mut removed = 0
    mut unavailable = 0
    for app in (development-apps $roots) {
        if (unregister-app $app) {
            $removed += 1
        } else {
            $unavailable += 1
        }
    }
    print $"Unregistered ($removed) generated Gustty bundles. Build files are retained."
    if $unavailable > 0 {
        print $"Already absent or unavailable to Launch Services: ($unavailable) bundles."
    }
}

export def register-installed-app [app: path] {
    mut success = true
    # ditto preserves timestamps; refresh the bundle before registering its icon.
    let touch_error = try {
        if not ($app | path exists) { error make {msg: $"App not found: ($app)"} }
        checked /usr/bin/touch -c $app | ignore
        null
    } catch {|err| $err.msg }
    if $touch_error != null {
        $success = false
        print -e $"Could not refresh app modification time: ($touch_error)"
    }
    for command in [[$LSREGISTER -f $app] [/usr/bin/mdimport -i $app]] {
        let refresh_error = try {
            checked ($command | first) ...($command | skip 1) | ignore
            null
        } catch {|err| $err.msg }
        if $refresh_error != null {
            $success = false
            print -e $"Could not refresh app discovery: ($refresh_error)"
            print -e $"You can open ($app) from Finder."
        }
    }
    $success
}

# Xcode registers its build output even without installing it. A newer build
# sharing the installed identity can then receive that app's notification clicks.
# Restore discovery after a build, without installing or launching either copy.
export def preserve-installed-registration [built: path] {
    let installed = ($env.HOME | path join Applications Gustty.app)
    if ($built | path type) != "dir" or ($installed | path type) != "dir" { return }
    if ($built | path expand) == ($installed | path expand) { return }
    if (bundle-id $built) != "local.gustty.release" { return }
    if (bundle-id $installed) != "local.gustty.release" { return }
    unregister-app $built | ignore
    if not (register-installed-app $installed) {
        error make {msg: "Could not restore installed Gustty registration."}
    }
    print $"Kept installed Gustty registered: ($installed)"
}

# Use --list for a dry run; --extra-build-root PATH may be repeated.
def --wrapped main [...args: string] {
    mut roots = [$BUILD_ROOT]
    mut list_only = false
    mut remaining = $args
    while not ($remaining | is-empty) {
        let arg = ($remaining | first)
        $remaining = ($remaining | skip 1)
        if $arg == "--list" {
            $list_only = true
        } else if $arg in ["--help" "-h"] {
            print "Usage: app_registration.nu [--list] [--extra-build-root PATH ...]"
            print "List or unregister generated Gustty bundles, then refresh the installed app."
            return
        } else if $arg == "--extra-build-root" {
            if ($remaining | is-empty) or (($remaining | first) | str starts-with "--") {
                print -e "--extra-build-root requires a path."
                exit 2
            }
            $roots = ($roots | append ($remaining | first))
            $remaining = ($remaining | skip 1)
        } else if ($arg | str starts-with "--extra-build-root=") {
            $roots = ($roots | append ($arg | str replace "--extra-build-root=" ""))
        } else {
            print -e "Usage: app_registration.nu [--list] [--extra-build-root PATH ...]"
            exit 2
        }
    }
    if $list_only {
        for app in (development-apps $roots) { print $app }
        return
    }
    try { unregister-builds $roots } catch {|err|
        print -e $"Could not clean app registrations: ($err.msg)"
        exit 1
    }
    let installed = ($env.HOME | path join Applications Gustty.app)
    if ($installed | path exists) and not (register-installed-app $installed) { exit 1 }
    print "Exclude the build-output folders in Spotlight > Search Privacy to prevent rediscovery."
}
