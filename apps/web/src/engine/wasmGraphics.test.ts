import { readFileSync } from "node:fs";
import { beforeEach, expect, test, vi } from "vitest";
import { BOARD_CENTER, GRID_SIZE, pick, PITCH, SNAP_RADIUS, type Vec2, world } from "../game/boardLayout";
import { loadWasmGraphics, loadWasmGraphicsFromBytes } from "./wasmGraphics";

//======================================================================================================================
// Graphics module loading
//======================================================================================================================
const bytes = readFileSync(new URL("../../public/wasm/graphics.wasm", import.meta.url));

//----------------------------------------------------------------------------------------------------------------------
const graphics = await loadWasmGraphicsFromBytes(bytes);

//----------------------------------------------------------------------------------------------------------------------
beforeEach(() => {
    graphics.beginBatch();
});

//----------------------------------------------------------------------------------------------------------------------
test.each(["application/wasm", "application/octet-stream"])("loads the binary served as %s", async contentType => {
    const url = "./wasm/graphics.wasm";
    const response = new Response(bytes, { headers: { "Content-Type": contentType } });
    const fetch = vi.fn().mockResolvedValue(response);
    vi.stubGlobal("fetch", fetch);
    const streaming = vi.spyOn(WebAssembly, "instantiateStreaming");
    try {
        const loaded = await loadWasmGraphics(url);
        expect(fetch).toHaveBeenCalledWith(url);
        if (contentType === "application/wasm") {
            expect(streaming).toHaveBeenCalledOnce();
        }
        expect(loaded.maxQuads).toBe(2048);
        expect(loaded.pickBoardCell(BOARD_CENTER.x, BOARD_CENTER.y)).toBe(84);
    } finally {
        streaming.mockRestore();
        vi.unstubAllGlobals();
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("loads bytes when the browser lacks streaming instantiation", async () => {
    const wasm = Object.create(WebAssembly, { instantiateStreaming: { value: undefined } });
    const response = new Response(bytes, { headers: { "Content-Type": "application/wasm" } });
    vi.stubGlobal("WebAssembly", wasm);
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(response));
    try {
        const loaded = await loadWasmGraphics();
        expect(loaded.maxQuads).toBe(2048);
    } finally {
        vi.unstubAllGlobals();
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("reports an HTTP error before attempting to compile the response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response(bytes, { status: 404 })));
    try {
        await expect(loadWasmGraphics()).rejects.toThrow(/404/);
    } finally {
        vi.unstubAllGlobals();
    }
});

//======================================================================================================================
// Quad geometry and vertex storage
//======================================================================================================================
const tint = [1, 0.75, 0.5, 0.25] as const;

//----------------------------------------------------------------------------------------------------------------------
test("projects TL, TR, BR and BL into NDC with their UVs and tint", () => {
    expect(graphics.pushQuad(240, -135, 960, 540, 0, 0.125, 0.25, 0.5, 1, ...tint)).toBe(0);
    expect(graphics.getQuadCount()).toBe(1);
    expect(graphics.vertexDataView()).toEqual(new Float32Array([
        -0.25, 0.75, 0.125, 0.25, ...tint,
        0.75, 0.75, 0.5, 0.25, ...tint,
        0.75, -0.25, 0.5, 1, ...tint,
        -0.25, -0.25, 0.125, 1, ...tint,
    ]));
});

//----------------------------------------------------------------------------------------------------------------------
test("a positive quarter turn rotates clockwise about the quad center before projection", () => {
    graphics.pushQuad(96, 54, 540, 192, Math.PI / 2, 0, 0, 1, 1, ...tint);
    const expected = [
        0.2, 0.4, 0, 0, ...tint,
        0.2, -0.6, 1, 0, ...tint,
        0, -0.6, 1, 1, ...tint,
        0, 0.4, 0, 1, ...tint,
    ];
    const vertices = graphics.vertexDataView();
    expected.forEach((value, index) => expect(vertices[index]).toBeCloseTo(value, 6));
});

//----------------------------------------------------------------------------------------------------------------------
test("bounded upload views share the vertex memory across batches", () => {
    expect(graphics.vertexDataView()).toHaveLength(0);
    graphics.pushQuad(0, 0, 960, 540, 0, 0, 0, 1, 1, ...tint);
    graphics.pushQuad(480, 270, 960, 540, 0, 0, 0, 1, 1, ...tint);
    const first = graphics.vertexDataView(1);
    const batch = graphics.vertexDataView();
    expect(first).toHaveLength(32);
    expect(batch).toHaveLength(64);
    expect(first.buffer).toBe(batch.buffer);
    expect(first[0]).toBe(-0.5);
    expect(batch[32]).toBe(0);
    for (const count of [-1, 1.5, NaN, 3]) {
        expect(() => graphics.vertexDataView(count)).toThrow(RangeError);
    }

    graphics.beginBatch();
    expect(graphics.getQuadCount()).toBe(0);
    expect(graphics.pushQuad(480, 0, 480, 540, 0, 0, 0, 1, 1, ...tint)).toBe(0);
    expect(first[0]).toBe(0.25);
});

//----------------------------------------------------------------------------------------------------------------------
test("the last slot is writable and a full batch refuses both quads and glyphs", () => {
    expect(graphics.maxQuads).toBe(2048);
    for (let i = 0; i < graphics.maxQuads; i++) {
        expect(graphics.pushQuad(i, 0, 2, 2, 0, 0, 0, 1, 1, ...tint)).toBe(i);
    }
    expect(graphics.pushQuad(0, 0, 96, 54, 0, 0, 0, 1, 1, ...tint)).toBe(-1);
    expect(graphics.pushGlyphQuad(0, 0, 24, 40, 65, ...tint)).toBe(-1);
    expect(graphics.getQuadCount()).toBe(2048);
    const vertices = graphics.vertexDataView();
    expect(vertices).toHaveLength(2048 * 32);
    expect(vertices[0]).toBeCloseTo(-1 / 960, 6);
    expect(vertices[2047 * 32]).toBeCloseTo(2046 / 960, 6);
});

//======================================================================================================================
// Bitmap font
//======================================================================================================================
test.each([
    { character: "!", column: 1, row: 0 },
    { character: "A", column: 1, row: 2 },
    { character: "~", column: 14, row: 5 },
])("maps '$character' to its full 24 by 40 cell without gutters", ({ character, column, row }) => {
    expect(graphics.pushGlyphQuad(0, 0, 24, 40, character.charCodeAt(0), ...tint)).toBe(0);
    const u0 = column / 16;
    const u1 = (column + 1) / 16;
    const v0 = row / 6;
    const v1 = (row + 1) / 6;
    const x = 12 / 960;
    const y = 20 / 540;
    expect(graphics.vertexDataView()).toEqual(new Float32Array([
        -x, y, u0, v0, ...tint,
        x, y, u1, v0, ...tint,
        x, -y, u1, v1, ...tint,
        -x, -y, u0, v1, ...tint,
    ]));
});

//----------------------------------------------------------------------------------------------------------------------
test("spaces and unsupported character codes consume no slots", () => {
    for (const code of [-1, 0, 31, 32, 127, 256]) {
        expect(graphics.pushGlyphQuad(0, 0, 24, 40, code, ...tint)).toBe(-1);
    }
    expect(graphics.getQuadCount()).toBe(0);
});

//======================================================================================================================
// Stone and winning line effects
//======================================================================================================================
test("placement overshoots with easeOutBack and settles at 0.18 seconds", () => {
    expect(graphics.evalPlacementPop(-1)).toBeCloseTo(0.4, 6);
    expect(graphics.evalPlacementPop(0)).toBeCloseTo(0.4, 6);
    expect(graphics.evalPlacementPop(0.045)).toBeCloseTo(0.51443736, 6);
    expect(graphics.evalPlacementPop(0.09)).toBeCloseTo(0.55227765, 6);
    expect(graphics.evalPlacementPop(0.18)).toBeCloseTo(0.54, 6);
    expect(graphics.evalPlacementPop(1)).toBeCloseTo(0.54, 6);
});

//----------------------------------------------------------------------------------------------------------------------
test("collapse alpha follows easeOutSine and stays transparent after 0.32 seconds", () => {
    expect(graphics.evalCollapseFlash(-1)).toBeCloseTo(0.32, 6);
    expect(graphics.evalCollapseFlash(0)).toBeCloseTo(0.32, 6);
    expect(graphics.evalCollapseFlash(0.16)).toBeCloseTo(0.32 * (1 - Math.SQRT1_2), 6);
    expect(graphics.evalCollapseFlash(0.32)).toBeCloseTo(0, 6);
    expect(graphics.evalCollapseFlash(1)).toBeCloseTo(0, 6);
});

//----------------------------------------------------------------------------------------------------------------------
test("winning alpha cycles smoothly from 0.68 to 1 and back every 1.6 seconds", () => {
    for (const start of [0, 1.6, 3.2]) {
        expect(graphics.evalWinPulse(start)).toBe(Math.fround(0.68));
        expect(graphics.evalWinPulse(start + 0.2)).toBeCloseTo(0.84 - 0.16 * Math.SQRT1_2, 6);
        expect(graphics.evalWinPulse(start + 0.4)).toBeCloseTo(0.84, 6);
        expect(graphics.evalWinPulse(start + 0.8)).toBe(1);
        expect(graphics.evalWinPulse(start + 1.2)).toBeCloseTo(0.84, 6);
    }
});

//======================================================================================================================
// Board picking
//======================================================================================================================
function expectPickParity(point: Vec2): void {
    const coord = pick(point);
    const expected = coord === null ? -1 : coord.y * GRID_SIZE + coord.x;
    expect(graphics.pickBoardCell(point.x, point.y), `(${point.x}, ${point.y})`).toBe(expected);
}

//----------------------------------------------------------------------------------------------------------------------
test("picking matches boardLayout at every intersection", () => {
    for (let y = 0; y < GRID_SIZE; y++) {
        for (let x = 0; x < GRID_SIZE; x++) {
            expectPickParity(world({ x, y }));
        }
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("picking matches boardLayout near the snap circle, gaps, board edges and invalid points", () => {
    const topLeft = world({ x: 0, y: 0 });
    const bottomRight = world({ x: 12, y: 12 });
    for (const radius of [SNAP_RADIUS - 0.1, SNAP_RADIUS, SNAP_RADIUS + 0.1]) {
        expectPickParity({ x: topLeft.x - radius, y: topLeft.y });
        expectPickParity({ x: bottomRight.x, y: bottomRight.y + radius });
        expectPickParity({ x: BOARD_CENTER.x + radius, y: BOARD_CENTER.y });
        expectPickParity({ x: BOARD_CENTER.x, y: BOARD_CENTER.y + radius });
        const offset = radius / Math.SQRT2;
        expectPickParity({ x: BOARD_CENTER.x + offset, y: BOARD_CENTER.y + offset });
    }
    expectPickParity({ x: BOARD_CENTER.x + PITCH / 2, y: BOARD_CENTER.y });
    expectPickParity({ x: -745, y: -439 });
    expectPickParity({ x: 166, y: 471 });
    for (const invalid of [NaN, Infinity, -Infinity]) {
        expectPickParity({ x: invalid, y: BOARD_CENTER.y });
        expectPickParity({ x: BOARD_CENTER.x, y: invalid });
    }
});
