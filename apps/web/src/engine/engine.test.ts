import { readFileSync } from "node:fs";
import { afterEach, expect, test, vi } from "vitest";
import * as colors from "./color";
import {
    AssetRegistry,
    type CameraSize,
    clientToWorld,
    computeTabletopCamera,
    computeViewport,
    DEFAULT_CAMERA,
    InputController,
    loadAssets,
    loadWasmGraphicsFromBytes,
    WebGLRenderer,
} from "./index";

//======================================================================================================================
// Observatory palette
//======================================================================================================================
test("normalizes byte colors and replaces alpha without changing the original", () => {
    const { rgb, rgba8, withAlpha } = colors;
    expect(rgba8(1, 64, 255, 128)).toEqual({ r: 1 / 255, g: 64 / 255, b: 1, a: 128 / 255 });
    expect(rgb(0x102030)).toEqual(rgba8(16, 32, 48, 255));
    expect(withAlpha(colors.WHITE, 0.3)).toEqual({ r: 1, g: 1, b: 1, a: 0.3 });
    expect(colors.WHITE).toEqual({ r: 1, g: 1, b: 1, a: 1 });
    expect(colors.BACKGROUND).toEqual(rgba8(12, 17, 26, 255));
    expect(colors.DISABLED).toEqual(withAlpha(rgb(0x131a26), 0.55));
});

//----------------------------------------------------------------------------------------------------------------------
test("matches the Observatory accent, text and panel colors", () => {
    const { CYAN, AMBER, GOLD, CORAL, PRIMARY, SECONDARY, MUTED, BORDER, ELEVATED, HOVER, PRESSED } = colors;
    expect([CYAN, AMBER, GOLD, CORAL, PRIMARY, SECONDARY, MUTED, BORDER, ELEVATED, HOVER, PRESSED]).toEqual([
        0x6ce5f5, 0xf59e6c, 0xf6d28b, 0xf2746b, 0xf1f7fc, 0x9bb0c9, 0x5c708a, 0x334862, 0x1e293b, 0x273549, 0x162032,
    ].map(colors.rgb));
});

//======================================================================================================================
// Framebuffer and client coordinates
//======================================================================================================================
test("centers pixel-aligned camera bounds in 16:9, ultrawide and portrait framebuffers", () => {
    expect(computeViewport(1280, 720)).toEqual({ x: 0, y: 0, width: 1280, height: 720 });
    expect(computeViewport(2560, 1080)).toEqual({ x: 320, y: 0, width: 1920, height: 1080 });
    expect(computeViewport(1080, 1920)).toEqual({ x: 0, y: 656, width: 1080, height: 608 });
});

//----------------------------------------------------------------------------------------------------------------------
test("keeps the short tabletop edge fixed while rounding and clamping the long edge", () => {
    expect(computeTabletopCamera(414, 896)).toEqual({ width: 1080, height: 2337 });
    expect(computeTabletopCamera(1024, 768)).toEqual({ width: 1440, height: 1080 });
    expect(computeTabletopCamera(900, 900)).toEqual({ width: 1080, height: 1080 });
    expect(computeTabletopCamera(300, 900)).toEqual({ width: 1080, height: 2430 });
    expect(computeTabletopCamera(900, 300)).toEqual({ width: 2430, height: 1080 });
});

//----------------------------------------------------------------------------------------------------------------------
test("maps pointer input to the same clamped tabletop bounds as the framebuffer", () => {
    const rect = { left: 0, top: 0, width: 3000, height: 1000 };
    const camera = computeTabletopCamera(rect.width, rect.height);
    expect(computeViewport(rect.width, rect.height, camera)).toEqual({ x: 375, y: 0, width: 2250, height: 1000 });
    expect(clientToWorld(375, 0, rect, camera)).toEqual({ x: -1215, y: -540 });
    expect(clientToWorld(2625, 1000, rect, camera)).toEqual({ x: 1215, y: 540 });
    expect(clientToWorld(374, 500, rect, camera)).toBeNull();
});

//----------------------------------------------------------------------------------------------------------------------
test("maps CSS corners and center to camera coordinates and excludes both side bars", () => {
    const rect = { left: 10, top: 20, width: 1280, height: 540 };
    expect(clientToWorld(170, 20, rect)).toEqual({ x: -960, y: -540 });
    expect(clientToWorld(650, 290, rect)).toEqual({ x: 0, y: 0 });
    expect(clientToWorld(1130, 560, rect)).toEqual({ x: 960, y: 540 });
    expect(clientToWorld(169, 20, rect)).toBeNull();
    expect(clientToWorld(1131, 560, rect)).toBeNull();
    expect(clientToWorld(10, 20, { ...rect, width: 0 })).toBeNull();
    expect(clientToWorld(10, 20, { ...rect, height: 0 })).toBeNull();
});

//----------------------------------------------------------------------------------------------------------------------
test("preserves fractional CSS edges in portrait view and ignores the top and bottom bars", () => {
    const rect = { left: 0, top: 0, width: 1080, height: 1920 };
    expect(clientToWorld(0, 656.25, rect)).toEqual({ x: -960, y: -540 });
    expect(clientToWorld(1080, 1263.75, rect)).toEqual({ x: 960, y: 540 });
    expect(clientToWorld(540, 656, rect)).toBeNull();
    expect(clientToWorld(540, 1264, rect)).toBeNull();
});

//======================================================================================================================
// Frame-latched input
//======================================================================================================================
afterEach(() => {
    vi.unstubAllGlobals();
});

//----------------------------------------------------------------------------------------------------------------------
function setupInput(getCamera?: () => CameraSize) {
    const canvas = Object.assign(new EventTarget(), {
        getBoundingClientRect: () => ({ left: 10, top: 20, width: 1280, height: 720 }),
    });
    const window = new EventTarget();
    vi.stubGlobal("window", window);
    const input = new InputController(canvas as HTMLCanvasElement, getCamera);

    function press(code: string, repeat = false): Event {
        const event = Object.assign(new Event("keydown", { cancelable: true }), { code, repeat });
        window.dispatchEvent(event);
        return event;
    }

    function pointer(type: string, props: Partial<PointerEvent> = {}, target: EventTarget = canvas): void {
        target.dispatchEvent(Object.assign(new Event(type), {
            pointerId: 1, isPrimary: true, button: 0, clientX: 650, clientY: 380, ...props,
        }));
    }

    return { input, window, press, pointer };
}

//----------------------------------------------------------------------------------------------------------------------
test("latches simultaneous keyboard actions once, ignores repeats and suppresses Tab and Space defaults", () => {
    const { input, press } = setupInput();
    const idle = input.poll();
    expect(idle).toEqual({
        mouse: null, mouseDown: false, clicked: false,
        escape: false, high: false, low: false, toggle: false, skip: false,
    });
    press("Digit1");
    press("Digit2");
    press("Escape");
    expect(press("Tab").defaultPrevented).toBe(true);
    expect(press("Space").defaultPrevented).toBe(true);
    const frame = input.poll();
    expect(frame).toEqual({ ...idle, high: true, low: true, escape: true, toggle: true, skip: true });

    press("Digit1", true);
    press("KeyO", true);
    press("Space", true);
    press("KeyX");
    expect(input.poll()).toEqual(idle);
    press("Numpad1");
    press("Numpad2");
    press("KeyO");
    expect(input.poll()).toEqual({ ...idle, high: true, low: true, toggle: true });
    input.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("tracks the primary pointer across polls and releases outside the canvas", () => {
    const { input, pointer, window } = setupInput();
    const idle = input.poll();
    pointer("pointerdown", { button: 2 });
    pointer("pointerdown", { isPrimary: false });
    expect(input.poll()).toEqual(idle);
    pointer("pointermove", { clientX: 10, clientY: 20 });
    expect(input.poll().mouse).toEqual({ x: -960, y: -540 });
    pointer("pointerdown");
    const down = input.poll();
    expect(down).toEqual({ ...idle, mouse: { x: 0, y: 0 }, mouseDown: true, clicked: true });
    pointer("pointerup", { pointerId: 2 }, window);
    expect(input.poll()).toEqual({ ...down, clicked: false });
    pointer("pointerleave");
    expect(input.poll()).toEqual({ ...idle, mouseDown: true });
    pointer("pointerup", {}, window);
    expect(input.poll()).toEqual(idle);
    input.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("retains brief clicks, clears held input on cancel or blur and removes listeners", () => {
    const { input, pointer, press, window } = setupInput();
    pointer("pointerdown");
    pointer("pointerup");
    expect(input.poll()).toMatchObject({ clicked: true, mouseDown: false });
    pointer("pointerdown");
    pointer("pointercancel");
    expect(input.poll().mouseDown).toBe(false);
    pointer("pointerdown");
    window.dispatchEvent(new Event("blur"));
    expect(input.poll().mouseDown).toBe(false);

    const before = input.poll();
    input.dispose();
    pointer("pointerdown", { clientX: 100 });
    expect(press("Tab").defaultPrevented).toBe(false);
    expect(input.poll()).toEqual(before);
});

//----------------------------------------------------------------------------------------------------------------------
test("maps short taps through the active camera even when the touch leaves before polling", () => {
    let camera = DEFAULT_CAMERA;
    const { input, pointer } = setupInput(() => camera);
    pointer("pointermove", { clientY: 20 });
    expect(input.poll().mouse).toEqual({ x: 0, y: -540 });

    camera = computeTabletopCamera(720, 1280);
    pointer("pointerdown", { pointerType: "touch", clientY: 20 });
    pointer("pointerup", { pointerType: "touch" });
    pointer("pointerleave", { pointerType: "touch" });
    expect(input.poll()).toMatchObject({ mouse: { x: 0, y: -960 }, clicked: true, mouseDown: false });
    expect(input.poll()).toMatchObject({ mouse: null, clicked: false });
    input.dispose();
});

//======================================================================================================================
// WebGL capture
//======================================================================================================================
const publicDir = new URL("../../public/", import.meta.url);

//----------------------------------------------------------------------------------------------------------------------
const wasm = await loadWasmGraphicsFromBytes(readFileSync(new URL("wasm/graphics.wasm", publicDir)));

//----------------------------------------------------------------------------------------------------------------------
function mockWebGL() {
    const uploads: Float32Array[] = [];
    const draws: { texture: WebGLTexture | null; destination: number; count: number }[] = [];
    let texture: WebGLTexture | null = null;
    let destination = 0;
    const gl = {
        VERTEX_SHADER: 0x8b31, FRAGMENT_SHADER: 0x8b30, COMPILE_STATUS: 0x8b81, LINK_STATUS: 0x8b82,
        ARRAY_BUFFER: 0x8892, ELEMENT_ARRAY_BUFFER: 0x8893, STATIC_DRAW: 0x88e4, DYNAMIC_DRAW: 0x88e8,
        FLOAT: 0x1406, UNSIGNED_SHORT: 0x1403, UNSIGNED_BYTE: 0x1401, TRIANGLES: 4,
        SCISSOR_TEST: 0x0c11, COLOR_BUFFER_BIT: 0x4000, BLEND: 0x0be2,
        SRC_ALPHA: 0x0302, ONE_MINUS_SRC_ALPHA: 0x0303, ONE: 1,
        TEXTURE_2D: 0x0de1, TEXTURE0: 0x84c0, UNPACK_FLIP_Y_WEBGL: 0x9240, RGBA: 0x1908,
        TEXTURE_MIN_FILTER: 0x2801, TEXTURE_MAG_FILTER: 0x2800, LINEAR: 0x2601,
        TEXTURE_WRAP_S: 0x2802, TEXTURE_WRAP_T: 0x2803, CLAMP_TO_EDGE: 0x812f,

        createProgram: vi.fn(() => ({})),
        createShader: vi.fn((type: number) => ({ type })),
        shaderSource: vi.fn(), compileShader: vi.fn(), attachShader: vi.fn(), linkProgram: vi.fn(),
        getShaderParameter: vi.fn(() => true), getProgramParameter: vi.fn(() => true),
        getShaderInfoLog: () => "compile error", getProgramInfoLog: () => "link error",
        useProgram: vi.fn(), getUniformLocation: vi.fn(() => ({})), uniform1i: vi.fn(),
        createVertexArray: vi.fn(() => ({})), createBuffer: vi.fn(() => ({})),
        bindVertexArray: vi.fn(), bindBuffer: vi.fn(), bufferData: vi.fn(),
        enableVertexAttribArray: vi.fn(), vertexAttribPointer: vi.fn(),
        enable: vi.fn(), disable: vi.fn(), viewport: vi.fn(), clearColor: vi.fn(), clear: vi.fn(),
        createTexture: vi.fn(() => ({})), activeTexture: vi.fn(),
        pixelStorei: vi.fn(), texParameteri: vi.fn(), texImage2D: vi.fn(),
        bindTexture: vi.fn((_: number, value: WebGLTexture | null) => { texture = value; }),
        blendFunc: vi.fn((_: number, value: number) => { destination = value; }),
        bufferSubData: vi.fn((_: number, _offset: number, data: Float32Array) => {
            // Take a copy before the next WASM batch overwrites the shared vertex memory.
            uploads.push(data.slice());
        }),
        drawElements: vi.fn((_: number, count: number) => { draws.push({ texture, destination, count }); }),
        deleteTexture: vi.fn(), deleteBuffer: vi.fn(), deleteVertexArray: vi.fn(),
        deleteProgram: vi.fn(), deleteShader: vi.fn(),
    };
    return { gl, context: gl as unknown as WebGL2RenderingContext, uploads, draws };
}

//======================================================================================================================
// Texture loading and ownership
//======================================================================================================================
test("loads all manifest PNGs, the font and a white pixel with top-first linear, clamped sampling", async () => {
    const { gl, context } = mockWebGL();
    const workspaceRoot = new URL("../../../../", import.meta.url);
    const manifest = JSON.parse(readFileSync(new URL("data/manifest.json", workspaceRoot), "utf8"));
    const fetch = vi.fn(async (url: string) => new Response(readFileSync(new URL(url, workspaceRoot))));
    const close = vi.fn();
    vi.stubGlobal("fetch", fetch);
    vi.stubGlobal("createImageBitmap", async (blob: Blob) => {
        const header = new DataView(await blob.arrayBuffer());
        return { width: header.getUint32(16), height: header.getUint32(20), close };
    });

    const assets = await loadAssets(context);
    expect(fetch).toHaveBeenCalledWith("./data/manifest.json");
    expect(manifest.assets).toHaveLength(38);
    for (const { id, png, width, height } of manifest.assets) {
        expect(fetch).toHaveBeenCalledWith(`./${png}`);
        expect(assets.getSize(id)).toEqual({ width, height });
    }
    expect(fetch).toHaveBeenCalledWith("./data/font/ui_font.png");
    expect(assets.getSize("ui_font")).toEqual({ width: 384, height: 240 });
    expect(assets.getSize("pixel")).toEqual({ width: 1, height: 1 });
    expect(gl.pixelStorei).toHaveBeenCalledWith(gl.UNPACK_FLIP_Y_WEBGL, false);
    expect(gl.texImage2D).toHaveBeenCalledTimes(40);
    expect(gl.texImage2D).toHaveBeenCalledWith(
        gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255, 255, 255, 255]),
    );
    expect(gl.texParameteri).toHaveBeenCalledTimes(40 * 4);
    expect(gl.texParameteri).toHaveBeenCalledWith(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    expect(gl.texParameteri).toHaveBeenCalledWith(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    expect(gl.texParameteri).toHaveBeenCalledWith(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    expect(gl.texParameteri).toHaveBeenCalledWith(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    expect(close).toHaveBeenCalledTimes(39);
    assets.dispose();
    expect(gl.deleteTexture).toHaveBeenCalledTimes(40);
    expect(() => assets.get("pixel")).toThrow(/pixel/);
});

//----------------------------------------------------------------------------------------------------------------------
test("reports failed URLs under a custom base and releases decoded images and partial uploads", async () => {
    const { gl, context } = mockWebGL();
    const close = vi.fn();
    vi.stubGlobal("fetch", async (url: string) => {
        if (url === "/game/data/manifest.json") {
            return Response.json({ assets: [{ id: "board", png: "board.png" }] });
        }
        return new Response(null, { status: url === "/game/board.png" ? 200 : 404 });
    });
    vi.stubGlobal("createImageBitmap", async () => ({ width: 4, height: 4, close }));
    await expect(loadAssets(context, "/game")).rejects.toThrow("/game/data/font/ui_font.png (HTTP 404)");
    expect(close).toHaveBeenCalledOnce();
    expect(gl.deleteTexture).toHaveBeenCalledTimes(gl.createTexture.mock.calls.length);
});

//======================================================================================================================
// Rendering with the real graphics module
//======================================================================================================================
function setupRenderer() {
    const mock = mockWebGL();
    const assets = new AssetRegistry(mock.context, new Map([
        ["pixel", { texture: { name: "pixel" }, width: 1, height: 1 }],
        ["board", { texture: { name: "board" }, width: 1024, height: 1024 }],
        ["ui_font", { texture: { name: "font" }, width: 384, height: 240 }],
    ]));
    return { ...mock, assets, renderer: new WebGLRenderer(mock.context, wasm, assets) };
}

//----------------------------------------------------------------------------------------------------------------------
test("setCameraSize projects a portrait quad and ignores non-positive dimensions", async () => {
    const graphics = await loadWasmGraphicsFromBytes(readFileSync(new URL("wasm/graphics.wasm", publicDir)));
    graphics.setCameraSize(1080, 1920);
    graphics.setCameraSize(0, 500);
    graphics.setCameraSize(500, -100);
    graphics.pushQuad(0, 0, 1080, 1920, 0, 0, 0, 1, 1, 1, 1, 1, 1);
    const vertices = graphics.vertexDataView();
    expect([...vertices.slice(0, 2)]).toEqual([-1, 1]);
    expect([...vertices.slice(16, 18)]).toEqual([1, -1]);
});

//----------------------------------------------------------------------------------------------------------------------
test("links the sprite shaders and sets up the WASM vertex layout and static quad indices", () => {
    const { gl, renderer } = setupRenderer();
    const [[vertex, vertexSource], [fragment, fragmentSource]] = gl.shaderSource.mock.calls;
    expect(vertex).toEqual({ type: gl.VERTEX_SHADER });
    expect(fragment).toEqual({ type: gl.FRAGMENT_SHADER });
    expect(vertexSource).toMatch(/^#version 300 es/);
    expect(fragmentSource).toMatch(/^#version 300 es/);
    expect(fragmentSource).toContain("texture(u_tex, v_uv) * v_color");
    expect(gl.compileShader).toHaveBeenCalledTimes(2);
    expect(gl.linkProgram).toHaveBeenCalledOnce();
    expect(gl.uniform1i).toHaveBeenCalledWith(gl.getUniformLocation.mock.results[0].value, 0);
    expect(gl.vertexAttribPointer.mock.calls).toEqual([
        [0, 2, gl.FLOAT, false, 32, 0],
        [1, 2, gl.FLOAT, false, 32, 8],
        [2, 4, gl.FLOAT, false, 32, 16],
    ]);
    expect(gl.bufferData).toHaveBeenCalledWith(gl.ARRAY_BUFFER, wasm.maxQuads * 4 * 32, gl.DYNAMIC_DRAW);
    expect(gl.bufferData).toHaveBeenCalledWith(gl.ELEMENT_ARRAY_BUFFER, expect.any(Uint16Array), gl.STATIC_DRAW);
    const indices: Uint16Array = gl.bufferData.mock.calls[1][1];
    expect(indices.length).toBe(wasm.maxQuads * 6);
    expect([...indices.slice(0, 12)]).toEqual([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]);
    const last = wasm.maxQuads * 4 - 4;
    expect([...indices.slice(-6)]).toEqual([last, last + 1, last + 2, last, last + 2, last + 3]);
    expect(renderer.getTextureSize("board")).toEqual({ width: 1024, height: 1024 });
    renderer.dispose();
    expect(gl.deleteVertexArray).toHaveBeenCalledOnce();
    expect(gl.deleteBuffer).toHaveBeenCalledTimes(2);
    expect(gl.deleteShader).toHaveBeenCalledTimes(2);
    expect(gl.deleteProgram).toHaveBeenCalledOnce();
    expect(gl.deleteTexture).not.toHaveBeenCalled();
});

//----------------------------------------------------------------------------------------------------------------------
test("cleans up GL allocations if a shader fails to compile or the program fails to link", () => {
    const { gl, context } = mockWebGL();
    const assets = new AssetRegistry(context, new Map());
    gl.getShaderParameter.mockReturnValueOnce(false);
    expect(() => new WebGLRenderer(context, wasm, assets)).toThrow("compile error");
    gl.getProgramParameter.mockReturnValueOnce(false);
    expect(() => new WebGLRenderer(context, wasm, assets)).toThrow("link error");
    expect(gl.deleteShader).toHaveBeenCalledTimes(gl.createShader.mock.calls.length);
    expect(gl.deleteProgram).toHaveBeenCalledTimes(2);
    expect(gl.deleteBuffer).toHaveBeenCalledTimes(4);
    expect(gl.deleteVertexArray).toHaveBeenCalledTimes(2);
});

//----------------------------------------------------------------------------------------------------------------------
test("clears the entire framebuffer and batches consecutive sprites by texture and blend in draw order", () => {
    const { renderer, assets, gl, draws, uploads } = setupRenderer();
    renderer.beginFrame(2560, 1080);
    expect(gl.disable).toHaveBeenCalledWith(gl.SCISSOR_TEST);
    expect(gl.disable).toHaveBeenCalledBefore(gl.clear);
    expect(gl.clearColor).toHaveBeenCalledWith(12 / 255, 17 / 255, 26 / 255, 1);
    expect(gl.clear).toHaveBeenCalledWith(gl.COLOR_BUFFER_BIT);
    expect(gl.viewport).toHaveBeenCalledWith(320, 0, 1920, 1080);
    expect(gl.enable).toHaveBeenCalledWith(gl.BLEND);
    renderer.drawSprite("board", 0, 0, 1920, 1080);
    renderer.drawSprite("board", 0, 0, 540, 960, { rotation: Math.PI / 2, color: colors.CYAN });
    expect(draws).toHaveLength(0);
    renderer.drawSprite("pixel", 0, 0, 10, 20);
    renderer.drawSprite("pixel", 0, 0, 30, 40, { blend: "add" });
    renderer.endFrame();

    const board = assets.get("board").texture;
    const pixel = assets.get("pixel").texture;
    expect(draws).toEqual([
        { texture: board, destination: gl.ONE_MINUS_SRC_ALPHA, count: 12 },
        { texture: pixel, destination: gl.ONE_MINUS_SRC_ALPHA, count: 6 },
        { texture: pixel, destination: gl.ONE, count: 6 },
    ]);
    expect(gl.blendFunc.mock.calls).toEqual([[gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA], [gl.SRC_ALPHA, gl.ONE]]);
    expect(gl.drawElements).toHaveBeenCalledWith(gl.TRIANGLES, 12, gl.UNSIGNED_SHORT, 0);
    expect(gl.bufferSubData).toHaveBeenCalledWith(gl.ARRAY_BUFFER, 0, expect.any(Float32Array));
    expect(gl.bufferSubData.mock.calls[0][2].buffer).toBe(wasm.vertexDataView().buffer);
    expect(uploads.map(data => data.length)).toEqual([64, 32, 32]);
    expect([...uploads[0].slice(0, 8)]).toEqual([-1, 1, 0, 0, 1, 1, 1, 1]);
    expect(uploads[0][32]).toBeCloseTo(0.5);
    expect(uploads[0][33]).toBeCloseTo(0.5);
    expect(uploads[0].slice(36, 40)).toEqual(new Float32Array([108 / 255, 229 / 255, 245 / 255, 1]));

    renderer.beginFrame(1280, 720);
    renderer.endFrame();
    expect(draws).toHaveLength(3);
    renderer.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("centers printable cells, advances spaces, skips unsupported characters and samples glyphs top first", () => {
    const { renderer, assets, gl, draws, uploads } = setupRenderer();
    renderer.beginFrame(1920, 1080);
    renderer.drawText(" \n", 0, 0, 40);
    renderer.drawText("\x1f! \u2603~\x7f", 100, 50, 20, colors.withAlpha(colors.WHITE, 0.5));
    renderer.endFrame();
    expect(draws).toEqual([
        { texture: assets.get("ui_font").texture, destination: gl.ONE_MINUS_SRC_ALPHA, count: 12 },
    ]);
    const tint = [1, 1, 1, 0.5];
    expect(uploads[0]).toEqual(new Float32Array([
        82 / 960, -40 / 540, 1 / 16, 0, ...tint,
        94 / 960, -40 / 540, 2 / 16, 0, ...tint,
        94 / 960, -60 / 540, 2 / 16, 1 / 6, ...tint,
        82 / 960, -60 / 540, 1 / 16, 1 / 6, ...tint,
        106 / 960, -40 / 540, 14 / 16, 5 / 6, ...tint,
        118 / 960, -40 / 540, 15 / 16, 5 / 6, ...tint,
        118 / 960, -60 / 540, 15 / 16, 1, ...tint,
        106 / 960, -60 / 540, 14 / 16, 1, ...tint,
    ]));
    renderer.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("rotates glyphs and their centers around the label anchor in the active camera", () => {
    const { renderer, gl, uploads } = setupRenderer();
    renderer.beginFrame(540, 960, computeTabletopCamera(540, 960));
    expect(gl.viewport).toHaveBeenCalledWith(0, 0, 540, 960);
    renderer.drawText("! \u2603~", 100, 50, 20, colors.withAlpha(colors.WHITE, 0.5), Math.PI / 2);
    renderer.endFrame();

    const tint = [1, 1, 1, 0.5];
    const expected = [
        110 / 540, -32 / 960, 1 / 16, 0, ...tint,
        110 / 540, -44 / 960, 2 / 16, 0, ...tint,
        90 / 540, -44 / 960, 2 / 16, 1 / 6, ...tint,
        90 / 540, -32 / 960, 1 / 16, 1 / 6, ...tint,
        110 / 540, -56 / 960, 14 / 16, 5 / 6, ...tint,
        110 / 540, -68 / 960, 15 / 16, 5 / 6, ...tint,
        90 / 540, -68 / 960, 15 / 16, 1, ...tint,
        90 / 540, -56 / 960, 14 / 16, 1, ...tint,
    ];
    expect(uploads[0]).toHaveLength(expected.length);
    expected.forEach((value, index) => expect(uploads[0][index]).toBeCloseTo(value, 6));

    renderer.beginFrame(1920, 1080);
    renderer.drawSprite("pixel", 0, 0, 1920, 1080);
    renderer.endFrame();
    expect([...uploads[1].slice(0, 2)]).toEqual([-1, 1]);
    renderer.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("flushes a full batch before submitting another quad, even within a single label", () => {
    const { renderer, draws, uploads } = setupRenderer();
    renderer.beginFrame(1920, 1080);
    renderer.drawText("A".repeat(wasm.maxQuads + 1), 0, 0, 40);
    renderer.endFrame();
    expect(draws.map(draw => draw.count)).toEqual([wasm.maxQuads * 6, 6]);
    expect(uploads.map(data => data.length)).toEqual([wasm.maxQuads * 32, 32]);
    expect(wasm.getQuadCount()).toBe(0);
    renderer.dispose();
});
