# Reporting security vulnerabilities

Please report suspected vulnerabilities through
[GitHub's private reporting form](https://github.com/oir/gustty/security/advisories/new).
You can also find it under **Security → Report a vulnerability** on the repository.
Keep exploit details out of public issues and pull requests.

Include the commit and build number from **About Gustty**, your macOS version,
steps to reproduce the problem and its possible impact. Use a small example with
secrets, personal paths and conversation contents removed.

If the private reporting button is unavailable, open an issue asking for a
private contact method without including vulnerability details.

Gustty is experimental. Fixes target the current `main` branch; there are no
maintained older release branches or guaranteed response times.

## Trust boundaries

Native extensions run in Gustty's process with its privileges. Installation
approval records the bundle's fingerprint, but does not sandbox its code.
Only approve extensions you trust. See the
[extension installation and trust model](macos/gustty/extensions/README.md#installation-names-and-updates).

Gustty also trusts unrestricted programs running as your macOS user. Its local
control socket and user-owned configuration, extension and approval files do not
isolate it from those programs. An agent that should have restricted access needs
filesystem and process restrictions outside Gustty.
