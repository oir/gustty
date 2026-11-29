Gustty — licenses and source
============================

Gustty is a fork of Ghostty. The notices below cover Ghostty, libraries,
fonts, shell integration, themes and other resources used by the macOS app.
Some notices also cover build tools, test fixtures or optional components.
Each component retains its own license; these notices do not grant rights
to project names, logos or other trademarks.

Source and rebuilding
---------------------

For a published Gustty binary, the matching source archive and dependency
source archive are provided beside the app download at:

    https://github.com/oir/gustty/releases

Choose the release matching the commit and build shown in About Gustty.
The accompanying release JSON records both and the archive checksums.
Local development builds use the source checkout they were built from.

Gustty statically links GNU gettext's libintl under LGPL 2.1 or later and
uses z2d under MPL 2.0. The source archives include their pinned sources and
Gustty's build scripts. macos/gustty/RELEASING.md explains how to change
libintl or z2d and rebuild the app, including linking a modified libintl.
You may modify these libraries and reverse engineer the app to debug those
modifications as permitted by their licenses. No Gustty restriction takes
those rights away. You do not need the distributor's signing key to build
and run your own ad-hoc-signed copy.

The bash and zsh integration scripts contain GPL 3-or-later code. Their
editable source is also included directly in the app under
Contents/Resources/ghostty/shell-integration.

Exact dependency URLs, Zig package hashes, source revisions and notice
provenance are recorded in manifest.json beside this document. The original
notice files are kept in notices/. ThirdPartyNotices.txt combines them for
reading; the license texts themselves are unchanged apart from extracting
license comments from source files where no separate notice exists.

Acknowledgments
---------------

Portions of this software are copyright © 1996–2023 The FreeType Project
(www.freetype.org). All rights reserved. FreeType is used under its FreeType
License. Font families and theme authors have their own notices below.
