# Tablefront desktop icon

The redesigned icon uses a gold drawbridge over a teal water channel on a miniature battlefield tile. The command flag, gold rim and dark sidewalls preserve the original gold/teal tabletop identity while making the movable bridge recognizable.

## Saved assets

- [Transparent original PNG](../Assets/Branding/Tablefront.png): 1254 × 1254, RGBA with real transparency.
- [Windows icon](../Assets/Branding/Tablefront.ico): 32-bit frames at 16, 24, 32, 48, 64, 128 and 256 pixels.
- Current desktop copy: `%LOCALAPPDATA%\Tablefront\Branding\Tablefront-Desktop-v2.ico`, outside the installed payload.

The existing desktop shortcut uses that per-user icon and still targets `StartTablefront.exe`. Its arguments, working directory, AppUserModelID, window mode and hotkey were read back unchanged. A per-item shell notification refreshed the icon. Windows' own shortcut-icon rendering was inspected at 32 pixels, and the exported icon at 48 pixels. No game launch or Explorer restart was needed. The original shortcut and artwork were backed up under the local, ignored `Logs` directory.

The existing launcher build embeds the canonical `Assets/Branding/Tablefront.ico`, so future validated game packages can retain the new design when setup recreates its shortcuts. This desktop change does not itself replace the installed game executables.

## Generation

Mode: built-in `image_gen`, new transparent artwork. Pillow was used only to pack standard Windows ICO sizes from the generated PNG. The generated source remains in the image tool's output directory as well as the project asset above.

Final prompt:

```text
Use case: stylized-concept / logo-brand. Create one finished premium Windows desktop game icon for TABLEFRONT, an isometric tabletop real-time strategy game whose distinctive mechanic is a movable bridge. NEW original image, not a screenshot or a mockup. Composition: one large, compact, beautifully crafted isometric miniature battlefield tile, a chunky warm metallic-gold drawbridge crossing a vivid teal water channel, with one bold ivory-and-gold command flag planted at the far end. The bridge is the hero shape. Use only a few clean, strong sculpted forms so the image reads clearly at 48px; avoid tiny units, clutter, lettering, words, letters or numbers. Preserve the game's established palette: deep forest charcoal, saturated teal, warm antique gold and small ivory highlights. Polished stylized 3D tabletop miniature materials, precise bevels, restrained realistic lighting and shadows confined to the object, rich contrast and crisp edges. The tile itself forms a distinctive substantial diamond silhouette with dark thick sidewalls and a clean gold rim, not a round badge or a full square app background. Center the icon, occupying about 85 percent of the square canvas with safe padding on all sides. Transparent background with real alpha, no checkerboard, no surrounding scenery, no extra icons, no watermark. The result should feel like a commercially released tabletop strategy game and look recognizably different from a generic Unity icon.
```
