import { readFileSync } from "node:fs";
import { expect, test, vi } from "vitest";
import { AMBER, CYAN, loadWasmGraphicsFromBytes, type RenderSurface, withAlpha } from "../engine";
import { BOARD_SIZE, computeTabletopLayout, createBoardGeometry } from "./boardLayout";
import { type BoardRenderOptions, BoardView } from "./boardView";
import { Session } from "./session";

//======================================================================================================================
// Tabletop geometry
//======================================================================================================================
test.each([
    { width: 1080, height: 1080, size: 740, offset: 456 },
    { width: 1080, height: 1220, size: 880, offset: 526 },
    { width: 1400, height: 1080, size: 1010, offset: 614 },
    { width: 1080, height: 1920, size: 1010, offset: 640 },
    { width: 2430, height: 1080, size: 1010, offset: 640 },
])("opposing docks clear the centered board at $width x $height", ({ width, height, size, offset }) => {
    const layout = computeTabletopLayout({ width, height });
    const { portrait, board, blackDock, whiteDock, dockOffset, revealBarOffset } = layout;
    expect(portrait).toBe(width < height);
    expect(board.center).toEqual({ x: 0, y: 0 });
    expect(board.size).toBe(size);
    expect(dockOffset).toBe(offset);
    expect(revealBarOffset).toBe(size / 2 + 22);
    expect(blackDock).toEqual(portrait
        ? { x: 0, y: offset, rotation: 0 }
        : { x: -offset, y: 0, rotation: Math.PI / 2 });
    expect(whiteDock).toEqual(portrait
        ? { x: 0, y: -offset, rotation: Math.PI }
        : { x: offset, y: 0, rotation: -Math.PI / 2 });
    expect(dockOffset - 126 / 2).toBeGreaterThan(size / 2);
    expect(dockOffset + 126 / 2).toBeLessThan(Math.max(width, height) / 2);
    expect(455 + 68 / 2).toBeLessThan(Math.min(width, height) / 2);
});

//----------------------------------------------------------------------------------------------------------------------
test("scaled intersections, radial snaps and winning lines share the translated board origin", () => {
    const center = { x: 45, y: -85 };
    const board = createBoardGeometry(center, 768);
    expect(board.scale).toBe(0.75);
    expect(board.pitch).toBe(54);
    expect(board.snapRadius).toBe(54 * 0.48);
    expect(board.stoneSize).toBeCloseTo(128 * 0.54 * 768 / BOARD_SIZE);
    expect(board.reticleSize).toBeCloseTo(128 * 0.60 * 768 / BOARD_SIZE);
    expect(board.markerSize).toBeCloseTo(128 * 0.57 * 768 / BOARD_SIZE);
    expect(board.world({ x: 6, y: 6 })).toEqual(center);
    expect(board.pick({ x: center.x + 25, y: center.y })).toEqual({ x: 6, y: 6 });
    expect(board.pick({ x: center.x + 26, y: center.y })).toBeNull();
    const start = { x: 0, y: 12 };
    const end = { x: 12, y: 0 };
    for (const coord of [start, end]) expect(board.pick(board.world(coord))).toEqual(coord);
    const beam = board.beam({ start, end, color: "black", len: 13 });
    expect(beam.center).toEqual(center);
    expect(beam.length).toBeCloseTo(12 * 54 * Math.SQRT2);
    expect(beam.radians).toBeCloseTo(-Math.PI / 4);
});

//======================================================================================================================
// Tabletop rendering
//======================================================================================================================
const wasm = await loadWasmGraphicsFromBytes(
    readFileSync(new URL("../../public/wasm/graphics.wasm", import.meta.url)),
);

//----------------------------------------------------------------------------------------------------------------------
function setupBoard() {
    const view = new BoardView(wasm);
    const session = new Session();
    session.startLocal({ lowProb: 0 }, 13);
    const camera = { width: 1080, height: 1920 };
    const { board } = computeTabletopLayout(camera);

    function render(options: BoardRenderOptions = {}, armed = false, dt = 0) {
        const drawSprite = vi.fn<RenderSurface["drawSprite"]>();
        const surface = { drawSprite, drawText: vi.fn(), getTextureSize: vi.fn() };
        view.render(surface, session, board.center, "low", armed, dt, {
            geometry: board, camera, symmetricStones: true, stagedCoord: null, ...options,
        });
        return drawSprite.mock.calls.map(([id, x, y, width, height, style]) => ({
            id, x, y, width, height, ...style,
        }));
    }

    return { session, board, render };
}

//----------------------------------------------------------------------------------------------------------------------
test("the background covers both orientations and a raw hover never stages a stone", () => {
    const { board, render } = setupBoard();
    const portrait = render();
    expect(portrait).toMatchObject([
        { id: "desk_bg", x: 0, y: 0, height: 1920 },
        { id: "board_13x13", x: 0, y: 0, width: board.size, height: board.size },
    ]);
    expect(portrait[0].width).toBeCloseTo(1920 * 16 / 9);
    const [landscape] = render({ camera: { width: 2430, height: 1080 } });
    expect(landscape.width).toBe(2430);
    expect(landscape.height).toBeCloseTo(2430 * 9 / 16);
});

//----------------------------------------------------------------------------------------------------------------------
test("staged guides span the row and column under the symmetric preview, independent of hover", () => {
    const { board, render } = setupBoard();
    const stagedCoord = { x: 1, y: 9 };
    const { x, y } = board.world(stagedCoord);
    const span = board.pitch * 12;
    for (const armed of [false, true]) {
        const sprites = render({ stagedCoord }, armed);
        const color = withAlpha(armed ? AMBER : CYAN, 0.35);
        expect(sprites.slice(2, 6)).toMatchObject([
            { id: "pixel", x: 0, y, width: span, height: 2, color },
            { id: "pixel", x, y: 0, width: 2, height: span, color },
            { id: "stone_sym_black_70", x, y, width: board.stoneSize, height: board.stoneSize },
            { id: "hover_reticle", x, y, width: board.reticleSize, height: board.reticleSize },
        ]);
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("cached stones follow board resizes and keep their animation time until observation", () => {
    const { session, board, render } = setupBoard();
    const coord = { x: 2, y: 12 };
    session.submitMove({ coord, tier: "high" });
    const first = render({ stagedCoord: { x: 0, y: 0 } });
    expect(first[3]).toMatchObject({ id: "stone_sym_black_90", ...board.world(coord) });
    expect(first[3].width).toBeCloseTo(128 * wasm.evalPlacementPop(0) * board.size / BOARD_SIZE);
    expect(first[6].id).toBe("stone_sym_white_70");

    const camera = { width: 1080, height: 1080 };
    const { board: geometry } = computeTabletopLayout(camera);
    const position = geometry.world(coord);
    const resized = render({ geometry, camera, stagedCoord: coord }, false, 0.2);
    expect(resized.slice(2)).toMatchObject([
        { id: "stone_shadow", ...position, width: geometry.stoneSize },
        { id: "stone_sym_black_90", ...position, width: geometry.stoneSize },
        { id: "last_move_marker", ...position, width: geometry.markerSize },
    ]);
    expect(render({ geometry, camera, symmetricStones: false })[3].id).toBe("stone_prob_black_90");

    session.submitMove({ coord: { x: 0, y: 0 }, tier: "low", observe: true });
    const reveal = render({ geometry, camera });
    expect(reveal[4]).toMatchObject({ id: "stone_solid_black", ...geometry.world({ x: 0, y: 0 }) });
    expect(reveal.at(-1)).toMatchObject({ id: "board_surface_only", width: geometry.size, height: geometry.size });
});
