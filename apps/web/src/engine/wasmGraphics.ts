//======================================================================================================================
// AssemblyScript graphics exports
//======================================================================================================================
interface GraphicsExports extends WebAssembly.Exports {
    readonly memory: WebAssembly.Memory;
    version(): number;
    setCameraSize(width: number, height: number): void;
    getVertexBufferPtr(): number;
    getMaxQuads(): number;
    getVertexFloatStride(): number;
    beginBatch(): void;
    getQuadCount(): number;

    pushQuad(
        cx: number, cy: number,
        width: number, height: number,
        radians: number,
        u0: number, v0: number, u1: number, v1: number,
        r: number, g: number, b: number, a: number,
    ): number;

    pushGlyphQuad(
        cx: number, cy: number,
        width: number, height: number,
        charCode: number,
        r: number, g: number, b: number, a: number,
    ): number;

    evalPlacementPop(elapsed: number): number;
    evalCollapseFlash(elapsed: number): number;
    evalWinPulse(elapsed: number): number;
    pickBoardCell(worldX: number, worldY: number): number;
}

//======================================================================================================================
// WebGL batch access
//======================================================================================================================
export class WasmGraphics {
    private readonly vertices: Float32Array;
    private readonly floatsPerQuad: number;

    readonly maxQuads: number;
    readonly setCameraSize;
    readonly beginBatch;
    readonly getQuadCount;
    readonly pushQuad;
    readonly pushGlyphQuad;
    readonly evalPlacementPop;
    readonly evalCollapseFlash;
    readonly evalWinPulse;
    readonly pickBoardCell;

    constructor(instance: WebAssembly.Instance) {
        const wasm = instance.exports as GraphicsExports;
        if (wasm.version() !== 1) throw new Error("Unsupported graphics module version");

        this.maxQuads = wasm.getMaxQuads();
        this.floatsPerQuad = 4 * wasm.getVertexFloatStride();
        this.vertices = new Float32Array(
            wasm.memory.buffer,
            wasm.getVertexBufferPtr(),
            this.maxQuads * this.floatsPerQuad,
        );

        // WASM functions are bound to the instance and can be called directly on the render path.
        this.setCameraSize = wasm.setCameraSize;
        this.beginBatch = wasm.beginBatch;
        this.getQuadCount = wasm.getQuadCount;
        this.pushQuad = wasm.pushQuad;
        this.pushGlyphQuad = wasm.pushGlyphQuad;
        this.evalPlacementPop = wasm.evalPlacementPop;
        this.evalCollapseFlash = wasm.evalCollapseFlash;
        this.evalWinPulse = wasm.evalWinPulse;
        this.pickBoardCell = wasm.pickBoardCell;
    }

    /** Shares the static vertex buffer. Upload before the next batch overwrites it. */
    vertexDataView(quadCount?: number): Float32Array {
        const available = this.getQuadCount();
        const count = quadCount ?? available;
        if (!Number.isInteger(count) || count < 0 || count > available) {
            throw new RangeError("Quad count outside the current batch");
        }
        return this.vertices.subarray(0, count * this.floatsPerQuad);
    }
}

//======================================================================================================================
// Module loading
//======================================================================================================================
export async function loadWasmGraphics(url = "./wasm/graphics.wasm"): Promise<WasmGraphics> {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`Failed to fetch ${url} (HTTP ${response.status})`);

    if (typeof WebAssembly.instantiateStreaming !== "function") {
        return loadWasmGraphicsFromBytes(await response.arrayBuffer());
    }

    let source: WebAssembly.WebAssemblyInstantiatedSource;
    try {
        source = await WebAssembly.instantiateStreaming(response.clone());
    } catch {
        // Keep the original response readable if streaming rejects the server's MIME type.
        return loadWasmGraphicsFromBytes(await response.arrayBuffer());
    }
    return new WasmGraphics(source.instance);
}

//----------------------------------------------------------------------------------------------------------------------
export async function loadWasmGraphicsFromBytes(bytes: BufferSource): Promise<WasmGraphics> {
    const { instance } = await WebAssembly.instantiate(bytes);
    return new WasmGraphics(instance);
}
