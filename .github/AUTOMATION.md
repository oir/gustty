# Gustty automation

[Gustty checks](workflows/gustty-checks.yml) runs on pushes to `main`, pull
requests targeting `main`, and manual dispatch. It uses a GitHub-hosted Ubuntu
runner with a ten-minute timeout and read-only access to repository contents.
Checkout uses a pinned commit and does not persist its Git credentials.

The workflow runs Python and shell syntax checks, shell integration tests, and
offline tests for the test runner and its evidence validation. It needs no
repository secrets and does not publish artifacts or releases. Native macOS
builds and tests remain manual; see the [test guide](../test/gustty/README.md).
Dependabot checks the pinned GitHub Actions dependencies weekly.

Ghostty's release, publishing, Linux packaging, vouch, milestone, and scheduled
maintenance workflows have been removed. When merging upstream changes, review
`.github/` changes before bringing those workflows back. The files under
`scripts/` remain available as upstream development helpers.
