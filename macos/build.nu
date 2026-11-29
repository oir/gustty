#!/usr/bin/env nu

# Build the macOS Gustty app using xcodebuild with a clean environment
# to avoid Nix shell interference (NIX_LDFLAGS, NIX_CFLAGS_COMPILE, etc.).

use gustty/app_registration.nu preserve-installed-registration

def main [
    --scheme: string = "Ghostty"       # Xcode scheme (Ghostty, GusttyBaseline, GusttyPerformance, DockTilePlugin)
    --configuration: string = "Debug"  # Build configuration (Debug, Release, ReleaseLocal)
    --action: string = "build"         # xcodebuild action (build, test, clean, etc.)
    --ui-tests                        # Explicitly enable desktop UI automation
    --only-testing: string             # Test target/class/method to run
    --test-plan: string                # Select an explicit Xcode test plan
    --result-bundle-path: path         # Save test results and attachments
    --derived-data-path: path          # Override Xcode's build/cache directory
    --products-dir: path              # Override the build products directory
    --app-bundle-id: string            # Override the app identity for an isolated build
    --architecture: string            # Build/test one macOS architecture (arm64 or x86_64)
    --disable-code-coverage           # Keep coverage instrumentation out of performance builds
] {
    let project = ($env.FILE_PWD | path join "Ghostty.xcodeproj")
    let build_dir = if $products_dir != null {
        $products_dir | path expand
    } else {
        $env.FILE_PWD | path join "build"
    }
    if $app_bundle_id != null and $configuration not-in [Debug Release ReleaseLocal] {
        error make {msg: "--app-bundle-id requires Debug, Release, or ReleaseLocal"}
    }

    # Xcode can retain removed resources in incremental products, including in
    # the signed Dock plugin. Recreate only those products when upgrading an
    # older build; Xcode's clean action would also delete logs under SYMROOT.
    let products = ($build_dir | path join $configuration)
    let legacy_icons = [
        "Gustty.app/Contents/Resources/Ghostty.icns"
        "Gustty.app/Contents/Resources/Ghostty.icon"
        "Gustty.app/Contents/PlugIns/DockTilePlugin.plugin/Contents/Resources/Assets.car"
        "DockTilePlugin.plugin/Contents/Resources/Assets.car"
    ]
    if $action in [build build-for-testing test archive] and (
        $legacy_icons | any {|relative| $products | path join $relative | path exists }
    ) {
        print "Rebuilding app products that contain obsolete Ghostty icon resources..."
        for name in [Gustty.app DockTilePlugin.plugin] {
            let product = ($products | path join $name)
            if ($product | path exists) { rm --recursive $product }
        }
    }

    # UI automation requires desktop access and remains opt-in.
    let skip_testing = if ($action in [test test-without-building]) and not $ui_tests {
        [-skip-testing GhosttyUITests]
    } else {
        []
    }

    mut extra_args = []
    if $configuration in [Debug Release ReleaseLocal] {
        # Stamp the app checkout, independently of the cached GhosttyKit build.
        let repo = ($env.FILE_PWD | path dirname)
        let commit = try {
            # Archives have no .git; don't borrow an enclosing checkout's hash.
            # A worktree's .git file is valid too. Missing Git is also supported.
            if ($repo | path join .git | path exists) {
                let revision = (do { ^git -C $repo rev-parse --short=9 HEAD } | complete)
                let status = (do { ^git -C $repo status --porcelain --untracked-files=normal } | complete)
                if $revision.exit_code == 0 and $status.exit_code == 0 {
                    let suffix = if ($status.stdout | str trim | is-empty) { "" } else { "-dirty" }
                    $"($revision.stdout | str trim)($suffix)"
                } else { "unknown" }
            } else { "unknown" }
        } catch { "unknown" }
        $extra_args = ($extra_args | append $"GUSTTY_BUILD_COMMIT=($commit)")
        # Reusing build 1 can leave Notification Center serving an older icon.
        # Give app builds a UTC build timestamp, including dirty rebuilds.
        # Pass it before Xcode processes Info.plist and signs the bundle.
        let build_version = (date now | date to-timezone UTC | format date "%Y%m%d.%H%M%S")
        $extra_args = ($extra_args | append $"CURRENT_PROJECT_VERSION=($build_version)")
    }
    if $architecture != null {
        if $architecture not-in [arm64 x86_64] {
            error make {msg: "--architecture must be arm64 or x86_64"}
        }
        $extra_args = ($extra_args | append [
            $"ARCHS=($architecture)" "ONLY_ACTIVE_ARCH=YES"
            -destination $"platform=macOS,arch=($architecture)"
        ])
    }
    if $disable_code_coverage {
        # Build settings also apply to ordinary builds, where the test-only
        # -enableCodeCoverage option is rejected. Disable mapping too so its
        # linker arguments do not pull the profiling runtime into the app.
        $extra_args = ($extra_args | append [
            "ENABLE_CODE_COVERAGE=NO" "CLANG_ENABLE_CODE_COVERAGE=NO" "CLANG_COVERAGE_MAPPING=NO"
        ])
        if $action in [test test-without-building build-for-testing] {
            $extra_args = ($extra_args | append [-enableCodeCoverage NO])
        }
    }
    if $test_plan != null {
        $extra_args = ($extra_args | append [-testPlan $test_plan])
    }
    if $only_testing != null {
        $extra_args = ($extra_args | append [-only-testing $only_testing])
    }
    if $result_bundle_path != null {
        $extra_args = ($extra_args | append [-resultBundlePath $result_bundle_path])
    }
    if $derived_data_path != null {
        $extra_args = ($extra_args | append [-derivedDataPath $derived_data_path])
    }
    if $ui_tests {
        # Desktop tests share focus, so they must run serially.
        $extra_args = ($extra_args | append [-parallel-testing-enabled NO])
    }
    mut test_env = if $ui_tests { ["TEST_RUNNER_GHOSTTY_RUN_UI_TESTS=1"] } else { [] }
    if $app_bundle_id != null {
        $extra_args = ($extra_args | append $"GHOSTTY_APP_BUNDLE_IDENTIFIER=($app_bundle_id)")
        let app_path = ($build_dir | path join $configuration "Gustty.app")
        $test_env = ($test_env | append [
            $"TEST_RUNNER_GHOSTTY_TEST_APP_BUNDLE_ID=($app_bundle_id)"
            $"TEST_RUNNER_GHOSTTY_TEST_APP_PATH=($app_path)"
        ])
    }

    (^env -i
        $"HOME=($env.HOME)"
        "PATH=/usr/bin:/bin:/usr/sbin:/sbin"
        ...$test_env
        xcodebuild
        -project $project
        -scheme $scheme
        -configuration $configuration
        $"SYMROOT=($build_dir)"
        ...$skip_testing
        ...$extra_args
        $action)
    let build_status = $env.LAST_EXIT_CODE
    if $build_status != 0 { exit $build_status }
    if $configuration in [Release ReleaseLocal] and $action in [build build-for-testing] {
        try {
            preserve-installed-registration ($build_dir | path join $configuration "Gustty.app")
        } catch {|err|
            # Registration is desktop integration, not compilation. Keep the
            # successful build usable if Launch Services is unavailable here.
            print -e $"Could not preserve installed app discovery: ($err.msg)"
        }
    }
}
