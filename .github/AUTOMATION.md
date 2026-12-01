# Gustty automation

[Gustty checks](workflows/gustty-checks.yml) runs on pushes to `main`, pull
requests targeting `main`, and manual dispatch. It uses a GitHub-hosted Ubuntu
runner with a ten-minute timeout and read-only access to repository contents.
Checkout uses a pinned commit and does not persist its Git credentials.

The workflow runs Python and shell syntax checks, shell integration tests, and
offline tests for the test runner and its evidence validation. It needs no
repository secrets and does not publish artifacts or releases. Native macOS
builds and tests remain manual; see the [test guide](../test/gustty/README.md).

Dependabot checks the pinned GitHub Actions dependencies weekly, as configured
in [dependabot.yml](dependabot.yml). The hosted `oir/gustty` repository also has
Dependabot vulnerability alerts and security updates enabled. Security updates
open PRs for supported vulnerable dependencies. Auto-merge is disabled; review
dependency PRs before merging. Dependencies in `build.zig.zon` are outside this
automatic coverage and need review when bringing in Ghostty's upstream updates.

Secret scanning and push protection are enabled too. Secret scanning reports
detected credentials; push protection blocks pushes containing supported secret
patterns. Findings appear under **Security and quality**, in
[Dependabot alerts](https://github.com/oir/gustty/security/dependabot) and
[secret-scanning alerts](https://github.com/oir/gustty/security/secret-scanning).
Report vulnerabilities in Gustty itself through
[private vulnerability reporting](../SECURITY.md).

These protections are GitHub repository settings, separate from the checks
workflow. If the repository is recreated, enable them again.

Ghostty's release, publishing, Linux packaging, vouch, milestone, and scheduled
maintenance workflows have been removed. When merging upstream changes, review
`.github/` changes before bringing those workflows back. The files under
`scripts/` remain available as upstream development helpers.
