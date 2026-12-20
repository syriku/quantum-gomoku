//======================================================================================================================
// Texture registry
//======================================================================================================================
export interface TextureEntry {
    readonly texture: WebGLTexture;
    readonly width: number;
    readonly height: number;
}

//----------------------------------------------------------------------------------------------------------------------
export class AssetRegistry {
    constructor(
        private readonly gl: WebGL2RenderingContext,
        private readonly textures: Map<string, TextureEntry>,
    ) {}

    get(id: string): TextureEntry {
        const entry = this.textures.get(id);
        if (!entry) throw new Error(`Unknown texture: ${id}`);
        return entry;
    }

    getSize(id: string): { readonly width: number; readonly height: number } {
        const { width, height } = this.get(id);
        return { width, height };
    }

    dispose(): void {
        for (const { texture } of this.textures.values()) this.gl.deleteTexture(texture);
        this.textures.clear();
    }
}

//======================================================================================================================
// Image loading and WebGL upload
//======================================================================================================================
interface Manifest {
    readonly assets: readonly { readonly id: string; readonly png: string }[];
}

//----------------------------------------------------------------------------------------------------------------------
async function fetchAsset(url: string): Promise<Response> {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`Failed to fetch ${url} (HTTP ${response.status})`);
    return response;
}

//----------------------------------------------------------------------------------------------------------------------
export async function loadAssets(gl: WebGL2RenderingContext, baseUrl = "./"): Promise<AssetRegistry> {
    const base = baseUrl.endsWith("/") ? baseUrl : `${baseUrl}/`;
    const response = await fetchAsset(`${base}data/manifest.json`);
    const manifest: Manifest = await response.json();
    const sources = [...manifest.assets, { id: "ui_font", png: "data/font/ui_font.png" }];
    const textures = new Map<string, TextureEntry>();
    const registry = new AssetRegistry(gl, textures);

    function upload(id: string, image?: ImageBitmap): void {
        if (textures.has(id)) throw new Error(`Duplicate texture: ${id}`);
        const texture = gl.createTexture();
        if (!texture) throw new Error(`Failed to create texture: ${id}`);
        textures.set(id, { texture, width: image?.width ?? 1, height: image?.height ?? 1 });

        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        if (image) {
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
        } else {
            const white = new Uint8Array([255, 255, 255, 255]);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, white);
        }
    }

    // Wait for every decode so even a failed load can release all successful bitmaps.
    const images = await Promise.allSettled(sources.map(async ({ id, png }) => {
        const response = await fetchAsset(base + png);
        const image = await createImageBitmap(await response.blob(), { premultiplyAlpha: "none" });
        return { id, image };
    }));

    try {
        // WASM assigns v=0 to the top vertices. Keep the first decoded row at the top.
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
        for (const result of images) {
            if (result.status === "rejected") throw result.reason;
            upload(result.value.id, result.value.image);
        }
        upload("pixel");
        return registry;
    } catch (error) {
        registry.dispose();
        throw error;
    } finally {
        gl.bindTexture(gl.TEXTURE_2D, null);
        for (const result of images) {
            if (result.status === "fulfilled") result.value.image.close();
        }
    }
}
