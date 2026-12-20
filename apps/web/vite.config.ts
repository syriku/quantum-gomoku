import { readFile, readFileSync } from "node:fs";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin, type PreviewServer, send, type ViteDevServer } from "vite";
import { findWebAsset, listWebAssets } from "./sharedAssets";

//======================================================================================================================
// Shared desktop and web assets
//======================================================================================================================
function serveAssets(server: ViteDevServer | PreviewServer): void {
    const assets = listWebAssets();
    server.middlewares.use((req, res, next) => {
        if (!req.url?.startsWith("/data/")) return next();
        if (req.method !== "GET" && req.method !== "HEAD") {
            res.writeHead(405, { Allow: "GET, HEAD" }).end();
            return;
        }

        const file = findWebAsset(assets, req.url);
        if (!file) {
            res.writeHead(404).end();
            return;
        }

        readFile(file, (error, bytes) => {
            if (error) return next(error);
            const type = file.endsWith(".png") ? "image/png" : "application/octet-stream";
            send(req, res, bytes, file.endsWith(".json") ? "application/json" : type, {});
        });
    });
}

//----------------------------------------------------------------------------------------------------------------------
const sharedAssets: Plugin = {
    name: "quantum-shared-assets",
    configureServer: serveAssets,
    configurePreviewServer: serveAssets,
    generateBundle() {
        for (const [fileName, file] of listWebAssets()) {
            this.emitFile({ type: "asset", fileName, source: readFileSync(file) });
        }
    },
};

//======================================================================================================================
// Vite configuration
//======================================================================================================================
export default defineConfig({
    base: "./",
    plugins: [react(), sharedAssets],
    // Keep desktop data outside Vite's direct /@fs/ access.
    server: {
        fs: { allow: [".", "../../libs/rules/src", "../../node_modules"] },
    },
});
