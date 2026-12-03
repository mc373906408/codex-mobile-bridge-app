# Desktop Bridge artwork

These unchanged originals and platform exports come from `try2love/codex-mobile-bridge`
**v2.2.2**, commit `4fff15109d6a67d88e42c9577a76db5f843e0ea8`.
`source.json` records each original path and SHA-256. Licensing follows the upstream
AGPL-3.0-only license; see the root `LICENSE` and `NOTICE`.

The light/dark mobile masters use the same terminal/phone art with an opaque
square background so iOS can apply its own icon mask. The desktop images retain
the desktop tile. Android adaptive foregrounds already include the upstream safe
inset; do not re-draw the art or add another mask. Android and Umeng notifications
share the upstream monochrome terminal-and-phone vector for system tinting.

Run `python3 scripts/generate_icons.py` with Pillow available to update the
tracked platform assets, or add `--check` for a read-only comparison. This script
never builds an application. Xcode produces required legacy icon sizes from the
light 1024px master and selects the dark appearance on supported iOS versions.
