# Gustty source icons

The images here use Gustty's inset terminal and curling wind icon. Generate them
from the [SVG layers](../macos/gustty/branding/Gustty.icon/Assets) on macOS:

```sh
swift macos/gustty/branding/generate.swift
```

- `gnome/`: sizes required by the inherited GTK build; Doxygen also uses the
  64-pixel image as its project logo.
- `icons/icon_512.png`: the image referenced by the inherited Snap configuration.

The same generator updates the macOS assets, documentation favicon and Windows
ICO. Keeping these resource paths does not add Gustty features to the inherited
non-macOS applications. See [Developing Gustty](../macos/gustty/HACKING.md) for
how the macOS icon is built and chosen.
