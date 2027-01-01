# Tokenory Duo Tone glyphs

These static glyphs are used inside the Tokenory app. The geometry matches the
iOS Duo Tone set in `tokenory-ios/docs/design/preview/icon-comparison-assets/duotone.js`.
The filter, search, sync, messages-square, hourglass, repeat, database, grid,
chart-line, layout-dashboard, tag, inbox, folders and sliders glyphs were
exported from the Kubai Duo Tone examples.

Kubai Icons are Copyright (c) 2026 Kubai087 and the Kubai Icons contributors.
The MIT license is bundled in `macos/Tokenory/Resources/Kubai-Icons-LICENSE.txt`.

The subscription chart-donut, speed chart-candlestick, turn list, turn detail clipboard and forecast telescope are exported
from the Kubai Duo Tone skill examples and are used under the Kubai Icons
License, which permits use of its example icons in a product.

Regenerate the appearance-aware macOS image assets with
`node script/generate_duotone_icons.mjs`. The main colors use the app's
light AccentColor in light appearance and a muted blue in dark appearance.
The main/supporting colors are #2E579E / #ABBCD8 in light appearance and
#7899CE / #C9D6EB in dark appearance. The supporting colors are 40%
of each main color over white.

The update notice also uses Kubai Duotone menu, mouse-pointer-click and bell
examples under the bundled Kubai Icons Skill License. Run
`node script/generate_duo_motion.mjs` to regenerate the 20-frame strips used
for hover and press feedback.
