import { readFileSync } from "node:fs";
import { afterEach, expect, test, vi } from "vitest";
import {
    AssetRegistry,
    loadAssets,
    loadWasmGraphics,
    loadWasmGraphicsFromBytes,
    type RenderSurface,
} from "../engine";
import { GameApp } from "./gameApp";

//======================================================================================================================
// Headless canvas and frame clock
//======================================================================================================================
const wasm = await loadWasmGraphicsFromBytes(
    readFileSync(new URL("../../public/wasm/graphics.wasm", import.meta.url)),
);

//----------------------------------------------------------------------------------------------------------------------
const renderer = {
    beginFrame: vi.fn(),
    drawSprite: vi.fn<RenderSurface["drawSprite"]>(),
    drawText: vi.fn<RenderSurface["drawText"]>(),
    endFrame: vi.fn(),
    dispose: vi.fn(),
};

//----------------------------------------------------------------------------------------------------------------------
vi.mock("../engine", async importOriginal => ({
    ...await importOriginal<typeof import("../engine")>(),
    loadWasmGraphics: vi.fn(),
    loadAssets: vi.fn(),
    WebGLRenderer: vi.fn(() => renderer),
}));

//----------------------------------------------------------------------------------------------------------------------
function setupHost() {
    const isContextLost = vi.fn(() => false);
    const loseContext = vi.fn(() => isContextLost.mockReturnValue(true));
    const gl = { isContextLost, getExtension: () => ({ loseContext }) };
    const assets = new AssetRegistry(gl as unknown as WebGL2RenderingContext, new Map());
    vi.spyOn(assets, "dispose");
    vi.mocked(loadWasmGraphics).mockResolvedValue(wasm);
    vi.mocked(loadAssets).mockResolvedValue(assets);

    const canvas = Object.assign(new EventTarget(), {
        style: { cursor: "" },
        isConnected: true,
        getContext: () => gl,
        getBoundingClientRect: () => ({ left: 0, top: 0, width: 960, height: 540 }),
    }) as unknown as HTMLCanvasElement;
    const host = Object.assign(new EventTarget(), { location: { search: "?local=1" }, devicePixelRatio: 2 });
    const request = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
    const cancel = vi.fn();
    vi.stubGlobal("window", host);
    vi.stubGlobal("requestAnimationFrame", request);
    vi.stubGlobal("cancelAnimationFrame", cancel);

    function frame(now: number) {
        renderer.drawSprite.mockClear();
        renderer.drawText.mockClear();
        request.mock.lastCall![0](now);
        return renderer.drawText.mock.calls.map(([text]) => text);
    }

    return { canvas, host, assets, frame, request, cancel, loseContext };
}

//----------------------------------------------------------------------------------------------------------------------
afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
    vi.clearAllMocks();
});

//======================================================================================================================
// Browser lifecycle and input
//======================================================================================================================
test("direct launch, HiDPI resizing and a reveal use the same input and clamped frame clock", async () => {
    const { canvas, host, frame } = setupHost();
    const app = await GameApp.create(canvas, { baseUrl: "/game" });
    expect(loadWasmGraphics).toHaveBeenCalledWith("/game/wasm/graphics.wasm");
    expect(loadAssets).toHaveBeenCalledWith(expect.anything(), "/game/");
    const center = { pointerId: 1, button: 0, clientX: 335, clientY: 278 };
    canvas.dispatchEvent(Object.assign(new Event("pointermove"), center));
    expect(frame(0)).toContain("BLACK TURN");
    expect([canvas.width, canvas.height]).toEqual([1920, 1080]);
    expect(canvas.style.cursor).toBe("pointer");
    host.devicePixelRatio = 1;
    host.dispatchEvent(Object.assign(new Event("keydown"), { code: "KeyO" }));
    canvas.dispatchEvent(Object.assign(new Event("pointerdown"), center));
    expect(frame(16)).toContain("RESUMING IN 5.0s");
    expect(renderer.beginFrame).toHaveBeenLastCalledWith(960, 540);
    const layers = renderer.drawSprite.mock.calls.map(([id]) => id);
    expect(layers).toContain("board_surface_only");
    expect(layers.indexOf("ui_panel_main")).toBeGreaterThan(layers.indexOf("board_surface_only"));
    frame(5016);
    expect(frame(10016)).toContain("RESUMING IN 4.5s");
    host.dispatchEvent(Object.assign(new Event("keydown"), { code: "Space" }));
    expect(frame(10032)).toContain("WHITE TURN");
    expect(canvas.style.cursor).toBe("default");
    app.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("context loss stops the loop, reports the error and releases resources once", async () => {
    const { canvas, host, assets, frame, cancel } = setupHost();
    const onError = vi.fn();
    const app = await GameApp.create(canvas, { startLocal: false, onError });
    expect(frame(0)).toContain("LOCAL MATCH");
    const lost = new Event("webglcontextlost", { cancelable: true });
    canvas.dispatchEvent(lost);
    expect(lost.defaultPrevented).toBe(true);
    expect(onError).toHaveBeenCalledWith(expect.any(Error));
    expect(cancel).toHaveBeenCalledWith(1);
    app.dispose();
    expect(assets.dispose).toHaveBeenCalledOnce();
    expect(renderer.dispose).toHaveBeenCalledOnce();
    const space = Object.assign(new Event("keydown", { cancelable: true }), { code: "Space" });
    expect(host.dispatchEvent(space)).toBe(true);
});

//----------------------------------------------------------------------------------------------------------------------
test("unmounting during loading releases a detached canvas before the next frame", async () => {
    const { canvas, loseContext, request } = setupHost();
    const controller = new AbortController();
    const pending = GameApp.create(canvas, { signal: controller.signal });
    Object.assign(canvas, { isConnected: false });
    controller.abort();
    expect(loseContext).toHaveBeenCalledOnce();
    await expect(pending).rejects.toMatchObject({ name: "AbortError" });
    expect(loadAssets).not.toHaveBeenCalled();
    expect(request).not.toHaveBeenCalled();
});

//----------------------------------------------------------------------------------------------------------------------
test("failure before the first animation frame releases both renderer and assets", async () => {
    const { canvas, request, assets } = setupHost();
    request.mockImplementationOnce(() => { throw new Error("Frame unavailable"); });
    await expect(GameApp.create(canvas)).rejects.toThrow("Frame unavailable");
    expect(renderer.dispose).toHaveBeenCalledOnce();
    expect(assets.dispose).toHaveBeenCalledOnce();
});

//======================================================================================================================
// Tabletop launch and camera changes
//======================================================================================================================
test("a tabletop URL maps quick taps to the portrait board immediately after rotation", async () => {
    const { canvas, host, frame } = setupHost();
    host.location.search = "?local=1&mode=tabletop";
    const app = await GameApp.create(canvas);
    frame(0);
    Object.assign(canvas, { getBoundingClientRect: () => ({ left: 0, top: 0, width: 540, height: 960 }) });

    // The bottom intersection is outside the old landscape viewport on the resized canvas.
    const y = 6 * 72 * 1010 / 1024;
    function tap(now: number) {
        const touch = { pointerType: "touch", pointerId: 1, button: 0, clientX: 270, clientY: 480 + y / 2 };
        for (const type of ["pointerdown", "pointerup", "pointerleave"]) {
            canvas.dispatchEvent(Object.assign(new Event(type), touch));
        }
        frame(now);
    }
    function position(texture: string) {
        return renderer.drawSprite.mock.calls.find(([id]) => id === texture)?.slice(1, 3);
    }

    tap(16);
    expect(renderer.beginFrame).toHaveBeenLastCalledWith(1080, 1920, { width: 1080, height: 1920 });
    expect(position("hover_reticle")).toEqual([0, y]);
    expect(position("last_move_marker")).toBeUndefined();
    tap(32);
    expect(position("hover_reticle")).toBeUndefined();
    expect(position("last_move_marker")).toEqual([0, y]);
    expect(position("stone_sym_black_90")).toEqual([0, y]);
    app.dispose();
});

//----------------------------------------------------------------------------------------------------------------------
test("an explicit desktop option overrides the URL until the menu switches the camera", async () => {
    const { canvas, host, frame } = setupHost();
    host.location.search = "?mode=tabletop";
    Object.assign(canvas, { getBoundingClientRect: () => ({ left: 0, top: 0, width: 960, height: 720 }) });
    const app = await GameApp.create(canvas, { playMode: "desktop" });
    expect(frame(0)).toContain("[SPACE] SKIP REVEAL");
    expect(renderer.beginFrame).toHaveBeenLastCalledWith(1920, 1440);
    const [, x, y] = renderer.drawText.mock.calls.find(([text]) => text === "TABLETOP")!;
    canvas.dispatchEvent(Object.assign(new Event("pointerdown"), {
        pointerId: 1, button: 0, clientX: 480 + x / 2, clientY: 360 + y / 2,
    }));
    frame(16);
    expect(frame(32)).toContain("TAP TO AIM - TAP AGAIN TO PLACE");
    expect(renderer.beginFrame).toHaveBeenLastCalledWith(1920, 1440, { width: 1440, height: 1080 });
    app.dispose();
});
