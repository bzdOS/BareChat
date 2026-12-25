# App icon source set

The stamp script installs these icons into a working copy:

    python3 scripts/stamp_app_icons.py [--worktree DIR] [--dry-run]

It copies every PNG named by `ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json`
from `ios/` here and every PNG named by the macOS `Contents.json` from `macos/`
here, then adds `libbarechat_core.a` to the `:output_files` of the
`Build BareChat core` script phase in both `barechat_core.podspec` files.

## Provenance

The design icon set: the green gradient with the white bubble-and-node mark,
rendered from the design's SVG files. The iOS files are opaque RGB (PNG color
type 2), so the 1024 icon carries no alpha channel; the macOS files keep the
transparent margin around the rounded square.

## Check

    cd scripts/brand/icons && sha256sum -c MANIFEST.sha256
