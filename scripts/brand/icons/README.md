# App icon source set

The stamp script installs these icons into a working copy:

    python3 scripts/stamp_app_icons.py [--worktree DIR] [--dry-run]

It copies every PNG named by `ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json`
from `ios/` here and every PNG named by the macOS `Contents.json` from `macos/`
here, then adds `libbarechat_core.a` to the `:output_files` of the
`Build BareChat core` script phase in both `barechat_core.podspec` files.

## Provenance

The design icon set is not in this repository. These files are a stand-in made
from the repository's own brand assets: `assets/logo/img/logo_foreground.png`
composited over `assets/logo/img/logo_background.png` at 1024x1024, then
downscaled with Lanczos to the pixel size each `Contents.json` entry names.
Every file is opaque RGB (PNG color type 2), so the 1024 iOS icon carries no
alpha channel. Replace them with the design set when it lands: the stamp copies
whatever is here, and `MANIFEST.sha256` records what was here.

## Check

    cd scripts/brand/icons && sha256sum -c MANIFEST.sha256
