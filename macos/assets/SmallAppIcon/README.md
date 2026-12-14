# Option C optical app icons

These editable, self-contained SVG masters preserve Option C's shaded blue geometry. Artwork is enlarged by exactly 5% relative to the optical reference viewBoxes recorded in metadata.json. Canvases stay 16 and 32 points. Each 1x/2x catalog PNG is rasterized directly from its SVG; bitmap enlargement is not used.

Generate into a new directory with `node scripts/render-small-svg-icons.cjs OUTPUT_DIRECTORY`. Verify the checked-in catalog with the same command and `--check`. Node and Sharp are build-time tools, not app dependencies; Sharp can be supplied through NODE_PATH. `scripts/generate-identity-assets.sh` uses these masters for every application and worker icon size and the sidebar image. Use `--all-sizes` with the renderer to export or verify all ten AppIcon slots. The 16pt optical master owns the 16pt slots; the selected 32pt master supplies all larger canvases directly at their destination density.
