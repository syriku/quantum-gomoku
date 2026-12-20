import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { expect, test } from "vitest";
import { findWebAsset, listWebAssets } from "../sharedAssets";

//======================================================================================================================
// Asset manifest and PNG headers
//======================================================================================================================
interface Manifest {
    board_geometry: {
        width: number;
        height: number;
        grid_size: number;
        margin: number;
        pitch: number;
    };
    assets: { png: string; width: number; height: number }[];
}

//----------------------------------------------------------------------------------------------------------------------
const workspaceRoot = new URL("../../../", import.meta.url);

//----------------------------------------------------------------------------------------------------------------------
const manifestFile = new URL("data/manifest.json", workspaceRoot);

//----------------------------------------------------------------------------------------------------------------------
const manifest: Manifest = JSON.parse(readFileSync(manifestFile, "utf8"));

//----------------------------------------------------------------------------------------------------------------------
const webAssets = listWebAssets();

//----------------------------------------------------------------------------------------------------------------------
function checkPng(path: string, width: number, height: number): void {
    const file = new URL(path, workspaceRoot);
    expect(findWebAsset(webAssets, `/${path}`), path).toBe(fileURLToPath(file));

    const png = readFileSync(file);
    expect(png.length, path).toBeGreaterThanOrEqual(24);
    expect(png.toString("latin1", 0, 8), path).toBe("\x89PNG\r\n\x1a\n");
    expect(png.toString("latin1", 12, 16), path).toBe("IHDR");
    expect(png.readUInt32BE(16), path).toBe(width);
    expect(png.readUInt32BE(20), path).toBe(height);
}

//======================================================================================================================
// Public assets
//======================================================================================================================
test("the 13x13 board uses the original grid spacing and margins", () => {
    expect(manifest.board_geometry).toMatchObject({
        grid_size: 13,
        width: 1024,
        height: 1024,
        margin: 80,
        pitch: 72,
    });
});

//----------------------------------------------------------------------------------------------------------------------
test.each(manifest.assets)("$png has the declared PNG dimensions", ({ png, width, height }) => {
    checkPng(png, width, height);
});

//----------------------------------------------------------------------------------------------------------------------
test("the UI font has 16 columns and 6 rows of 24x40 cells", () => {
    checkPng("data/font/ui_font.png", 16 * 24, 6 * 40);
});

//======================================================================================================================
// Vite asset filtering
//======================================================================================================================
test("Vite publishes only the shared manifest, fonts and textures", () => {
    expect(findWebAsset(webAssets, "/data/manifest.json?v=1")).toBe(fileURLToPath(manifestFile));
    for (const name of webAssets.keys()) {
        expect(name).toMatch(/^data\/(?:manifest\.json$|font\/|texture\/)/);
    }
});

//----------------------------------------------------------------------------------------------------------------------
test.each([
    "/data/config/quantum.ini",
    "/data/font/../manifest.json",
    "/data/texture/../config/board.ini",
    "/data/texture/%2e%2e%2fconfig%2fquantum.ini",
    "/data/font/..%5cconfig%5cquantum.ini",
    "/data/texture/../../package.json",
    "/data/font/%zz",
])("Vite refuses %s", url => {
    expect(findWebAsset(webAssets, url)).toBeUndefined();
});
