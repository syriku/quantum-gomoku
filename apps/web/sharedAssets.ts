import { readdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

//======================================================================================================================
// Shared data exposed by the web client
//======================================================================================================================
export function listWebAssets(): Map<string, string> {
    const assets = new Map<string, string>();

    function collect(directory: string, prefix: string): void {
        for (const entry of readdirSync(directory, { withFileTypes: true })) {
            const name = `${prefix}/${entry.name}`;
            const file = join(directory, entry.name);
            if (entry.isFile()) {
                if (prefix !== "data" || name === "data/manifest.json") assets.set(name, file);
            } else if (entry.isDirectory()) {
                if (prefix !== "data" || name === "data/font" || name === "data/texture") collect(file, name);
            }
        }
    }

    collect(fileURLToPath(new URL("../../data/", import.meta.url)), "data");
    return assets;
}

//----------------------------------------------------------------------------------------------------------------------
export function findWebAsset(assets: ReadonlyMap<string, string>, url: string): string | undefined {
    // Only look up known file names. Never resolve a request path against the filesystem.
    try {
        const path = decodeURIComponent(url.split("?", 1)[0]);
        return assets.get(path.slice(1));
    } catch {
        return undefined;
    }
}
