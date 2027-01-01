// Where a test reads the vectors from. The adapter kit runs these tests
// twice for each file: on the true vectors, and on a folder in which that
// file is damaged, where the test must fail (packages/kit/rules.json, the
// rule `bytes`). It names the folder in KIT_VECTORS. Run by hand, a test
// reads packages/vectors.

import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

export const vectorsFolder: string = process.env.KIT_VECTORS && process.env.KIT_VECTORS !== ""
  ? process.env.KIT_VECTORS
  : fileURLToPath(new URL("../../vectors", import.meta.url));

export function vectorPath(name: string): string {
  return resolve(vectorsFolder, name);
}
