export function sanitizeFilenameBase(name: string): string {
  // oxlint-disable-next-line no-control-regex -- intentional: stripping control chars is the point.
  return name.trim().replace(/[<>:"/\\|?*\x00-\x1F]/g, "_");
}

/**
 * The plain name while it is free in `existingNames`; after that `<base> V2`, `V3`, ...,
 * one past the highest version present. Compared case-insensitively, as Windows file names
 * are. `extension` includes its dot.
 */
export function pickVersionedName(existingNames: string[], base: string, extension: string): string {
  const lowered = existingNames.map((name) => name.toLowerCase());
  if (!lowered.includes(`${base}${extension}`.toLowerCase())) {
    return base;
  }
  const escapedBase = base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const escapedExtension = extension.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const pattern = new RegExp(`^${escapedBase} V(\\d+)${escapedExtension}$`, "i");
  let highest = 1;
  for (const name of existingNames) {
    const match = name.match(pattern);
    if (match) {
      highest = Math.max(highest, Number(match[1]));
    }
  }
  return `${base} V${highest + 1}`;
}
