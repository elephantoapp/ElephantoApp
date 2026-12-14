# Active blue app icon

The current app catalog and Elephanto.icns are generated from these self-contained SVG masters by scripts/generate-identity-assets.sh. The blue rounded tile and approved white elephant/leaf replace the transparent blue mark that macOS displayed on a gray plate. The white paths come from SidebarBlueMark; each PNG is rendered directly at its destination size, with transparent space outside the rounded tile. metadata.json binds the selected sources.

The 16pt and 32pt masters preserve the approved outline and blue tile, with size-specific optical scale and a larger eye aperture. These are rendered directly at their native 1×/2× pixel dimensions. Larger icon geometry is unchanged. Native AppKit/ICNS slot verification and before/after evidence live under docs/qa/small-icon-clarity-20261030.

October 31: the 16pt silhouette is enlarged from 0.82 to 0.93, its eye is centered on a native pixel, and the subpixel tile outline is omitted. The original outer elephant/leaf contours and blue gradient remain. The 32pt and larger sources/exports are unchanged. Seven generator checks and all four offscreen native ICNS slot comparisons pass; original failing eye-contrast regression and a labeled native/nearest-neighbor comparison are retained under docs/qa/small-icon-clarity-20261031. Packaged and subjective installed acceptance are separate.
