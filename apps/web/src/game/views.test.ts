import { readFileSync } from "node:fs";
import { expect, test, vi } from "vitest";
import {
    AMBER,
    CYAN,
    DISABLED,
    GOLD,
    type InputFrame,
    loadWasmGraphicsFromBytes,
    PRESSED,
    type RenderSurface,
    rgba8,
    WHITE,
    withAlpha,
} from "../engine";
import { DEFAULT_CONFIG } from "@quantum/rules";
import { BOARD_CENTER, PITCH, type Vec2, world } from "./boardLayout";
import { BoardView, computePreview } from "./boardView";
import { Session } from "./session";
import { UiView } from "./uiView";
import { UiWidgets } from "./uiWidgets";

//======================================================================================================================
// Headless frames
//======================================================================================================================
const wasm = await loadWasmGraphicsFromBytes(
    readFileSync(new URL("../../public/wasm/graphics.wasm", import.meta.url)),
);

//----------------------------------------------------------------------------------------------------------------------
function surfaceSpy() {
    const drawSprite = vi.fn<RenderSurface["drawSprite"]>();
    const drawText = vi.fn<RenderSurface["drawText"]>();
    return {
        drawSprite,
        drawText,
        getTextureSize: vi.fn<RenderSurface["getTextureSize"]>(),
        get sprites() {
            return drawSprite.mock.calls.map(([id, x, y, width, height, options]) => ({
                id, x, y, width, height, ...options,
            }));
        },
        get labels() {
            return drawText.mock.calls.map(([text]) => text);
        },
    };
}

//----------------------------------------------------------------------------------------------------------------------
function setupUi() {
    const session = new Session();
    const view = new UiView();
    const widgets = new UiWidgets();
    function frame(input: Partial<InputFrame> = {}) {
        const surface = surfaceSpy();
        widgets.begin(surface, {
            mouse: null, mouseDown: false, clicked: false,
            escape: false, high: false, low: false, toggle: false, skip: false,
            ...input,
        });
        view.frame(widgets, session);
        return surface;
    }
    return { session, view, widgets, frame };
}

//----------------------------------------------------------------------------------------------------------------------
function setupBoard() {
    const session = new Session();
    const board = new BoardView(wasm);
    function render(dt = 0, mouse: Vec2 | null = null, armed = false) {
        const surface = surfaceSpy();
        board.render(surface, session, mouse, "high", armed, dt);
        return surface.sprites;
    }
    return { session, board, render };
}

//----------------------------------------------------------------------------------------------------------------------
function finishWithBothColors(session: Session): void {
    // All low stones flip, producing two diagonals. White observes and wins the tie.
    session.startLocal({ lowProb: 0 }, 0);
    for (let y = 0; y < 5; y++) {
        session.submitMove({ coord: { x: y, y }, tier: "low" });
        session.submitMove({ coord: { x: 12 - y, y }, tier: "low", observe: y === 4 });
    }
    expect(session.state).toBe("finished");
}

//======================================================================================================================
// Screen routing and match controls
//======================================================================================================================
test("the menu starts a local match and Escape disarms, leaves, then keeps the menu open", () => {
    const { session, view, widgets, frame } = setupUi();
    const menu = frame();
    expect(menu.sprites[0]).toMatchObject({ id: "ui_panel_modal", x: 0, y: 0, width: 640, height: 520 });
    expect(menu.labels.join(" ")).not.toMatch(/\b(LAN|QUIT)\b/);
    for (const [text, x, y, height] of menu.drawText.mock.calls) {
        expect(text).toMatch(/^[\x20-\x7e]+$/);
        expect(Math.abs(x) + text.length * height * 0.3).toBeLessThan(320);
        expect(Math.abs(y) + height / 2).toBeLessThan(260);
    }
    const [, x, y] = menu.drawText.mock.calls.find(([text]) => text === "LOCAL MATCH")!;
    const held = frame({ mouse: { x, y }, mouseDown: true });
    expect(held.sprites.filter(sprite => sprite.id === "ui_btn_primary")).toMatchObject([
        { width: 360, height: 64, color: CYAN },
        { width: 356, height: 60, color: PRESSED },
    ]);
    expect(widgets.hoveredInteractive).toBe(true);
    expect(session.state).toBe("idle");
    frame({ mouse: { x, y }, clicked: true });
    expect(session.mode).toBe("local_hotseat");
    expect(session.match.config).toEqual(DEFAULT_CONFIG);
    const hud = frame({ toggle: true });
    expect(widgets.hoveredInteractive).toBe(false);
    expect(hud.labels).toEqual(expect.arrayContaining([
        "LOCAL 2P", "MOVES  0", "BLACK TURN", "ARMED: PLACE + OBSERVE",
    ]));
    expect(view.observeArmed).toBe(true);
    frame({ escape: true });
    expect(view.observeArmed).toBe(false);
    expect(session.state).toBe("playing");
    frame({ escape: true });
    expect(session.state).toBe("idle");
    expect(frame({ escape: true }).labels).toEqual(menu.labels);
    expect(session.state).toBe("idle");
});

//----------------------------------------------------------------------------------------------------------------------
test("shortcuts, placements, reveal clicks and cooldown follow the turn and reset on restart", () => {
    const { session, view, widgets, frame } = setupUi();
    session.startLocal({}, 42);
    const reveal = frame({ toggle: true, mouse: BOARD_CENTER, clicked: true });
    expect(session.state).toBe("revealing");
    expect(view.observeArmed).toBe(false);
    expect(reveal.labels).toEqual(expect.arrayContaining([
        "OBSERVATION - NO 5-IN-A-ROW", "RESUMING IN 5.0s", "SKIP [SPACE]", "OBS: 2/3", "90% LOCKED",
    ]));
    frame({ mouse: { x: -740, y: 0 }, clicked: true });
    expect(session.state).toBe("playing");
    frame({ mouse: BOARD_CENTER, clicked: true });
    expect(session.turnSeq).toBe(1);

    frame({ mouse: world({ x: 7, y: 6 }), clicked: true });
    expect(session.turnSeq).toBe(2);
    expect(view.tier).toBe("low");
    const locked = frame({ high: true, toggle: true, mouse: { x: 460, y: 87 }, clicked: true });
    expect(locked.labels).toContain("LOCKED");
    expect(locked.sprites).toContainEqual(expect.objectContaining({
        id: "ui_tier_card", x: 460, y: 87, width: 213, height: 133, color: DISABLED,
    }));
    expect(widgets.hoveredInteractive).toBe(false);
    expect(view.tier).toBe("low");
    expect(view.observeArmed).toBe(true);
    frame({ mouse: { x: 460, y: 409 }, clicked: true });
    frame();
    expect(session.matchId).toBe(2);
    expect(session.turnSeq).toBe(0);
    expect(view.tier).toBe("high");
    expect(view.observeArmed).toBe(false);
});

//----------------------------------------------------------------------------------------------------------------------
test("tier and observe buttons, Space and Skip advance to the two automatic endgame moves", () => {
    const { session, view, frame } = setupUi();
    session.startLocal({ observationsPerPlayer: 1 }, 23);
    frame({ mouse: { x: 700, y: 87 }, clicked: true });
    expect(view.tier).toBe("low");
    frame({ high: true });
    expect(view.tier).toBe("high");
    frame({ low: true });
    frame({ mouse: { x: 580, y: 214 }, clicked: true });
    frame({ mouse: BOARD_CENTER, clicked: true });
    expect(session.state).toBe("revealing");
    expect(session.match.lastMove?.move.tier).toBe("low");
    frame({ skip: true });
    expect(session.state).toBe("playing");
    frame({ mouse: world({ x: 7, y: 6 }), clicked: true, toggle: true });
    frame({ mouse: { x: 14, y: -492 }, clicked: true });
    expect(session.state).toBe("playing");
    const endgame = frame({ toggle: true });
    expect(view.observeArmed).toBe(false);
    expect(endgame.labels).toContain("ENDGAME   2 MOVES LEFT");
    expect(endgame.sprites).toContainEqual(expect.objectContaining({
        id: "pixel", x: 542.5, y: -329, width: 5, height: 5, color: GOLD,
    }));
    const last = frame({ mouse: world({ x: 8, y: 6 }), clicked: true });
    expect(last.labels).toContain("AUTO OBSERVE AFTER THIS MOVE");
    const result = frame({ mouse: world({ x: 9, y: 6 }), clicked: true });
    expect(result.labels).toEqual(expect.arrayContaining(["FINAL BOARD", "DRAW", "ENDGAME - NO 5-IN-A-ROW"]));
});

//----------------------------------------------------------------------------------------------------------------------
test.each([
    { button: "PLAY AGAIN", y: 215, state: "playing" },
    { button: "MAIN MENU", y: 409, state: "idle" },
])("a finished match offers $button", ({ button, y, state }) => {
    const { session, frame } = setupUi();
    finishWithBothColors(session);
    expect(frame().labels).toEqual(expect.arrayContaining([
        "WHITE WINS!", "BOTH CONNECTED - OBSERVER WINS", button,
    ]));
    frame({ mouse: { x: 580, y }, clicked: true });
    expect(session.state).toBe(state);
    expect(session.turnSeq).toBe(0);
    expect(session.observation()).toBeNull();
});

//======================================================================================================================
// Board preview and draw order
//======================================================================================================================
test("preview follows ownership, vacancies and reveal state", () => {
    const session = new Session();
    expect(computePreview(session, BOARD_CENTER, "high", true)).toBeNull();
    session.startLocal({}, 19);
    const preview = computePreview(session, BOARD_CENTER, "high", true)!;
    expect(preview).toEqual({ coord: { x: 6, y: 6 }, sprite: "stone_prob_black_90", armed: true });
    session.submitMove({ coord: preview.coord, tier: "high", observe: preview.armed });
    const empty = world({ x: 8, y: 6 });
    expect(computePreview(session, empty, "low", false)).toBeNull();
    session.requestSkipReveal();
    expect(computePreview(session, BOARD_CENTER, "low", false)).toBeNull();
    expect(computePreview(session, empty, "low", false)?.sprite).toBe("stone_prob_white_70");
});

//----------------------------------------------------------------------------------------------------------------------
test("the desk stays visible while the board adds a ghost, reticle and armed glow on a valid hover", () => {
    const { session, board, render } = setupBoard();
    expect(render()).toMatchObject([{ id: "desk_bg", x: 0, y: 0, width: 1920, height: 1080 }]);
    session.startLocal({}, 19);
    const plain = render(0, BOARD_CENTER);
    expect(board.hasInteractiveHover()).toBe(true);
    expect(plain).toMatchObject([
        { id: "desk_bg" },
        { id: "board_13x13", x: -290, y: 16, width: 910, height: 910 },
        { id: "stone_prob_black_90", ...BOARD_CENTER, width: 128 * 0.54, color: withAlpha(WHITE, 0.58) },
        { id: "hover_reticle", ...BOARD_CENTER, width: 128 * 0.6, color: WHITE },
    ]);
    const tint = rgba8(255, 83, 54, 255);
    expect(render(0, BOARD_CENTER, true).slice(2)).toMatchObject([
        { id: "stone_prob_black_90", color: rgba8(246, 210, 139, 170) },
        { id: "hover_reticle", color: tint },
        { id: "hover_reticle", color: tint, blend: "add" },
    ]);
    session.leave();
    expect(render(0, BOARD_CENTER)).toHaveLength(1);
    expect(board.hasInteractiveHover()).toBe(false);
});

//----------------------------------------------------------------------------------------------------------------------
test("only the new stone pops, then a reveal flashes over solid stones and the marker", () => {
    const { session, board, render } = setupBoard();
    session.startLocal({ lowProb: 0 }, 19);
    session.submitMove({ coord: { x: 6, y: 6 }, tier: "low" });
    const start = render(0, BOARD_CENTER);
    expect(board.hasInteractiveHover()).toBe(false);
    expect(start.slice(2)).toMatchObject([
        { id: "stone_shadow", ...BOARD_CENTER, width: 128 * 0.54 },
        { id: "stone_prob_black_70", ...BOARD_CENTER, width: 128 * wasm.evalPlacementPop(0) },
        { id: "last_move_marker", ...BOARD_CENTER, width: 128 * 0.57 },
    ]);
    expect(render(0.09)[3].width).toBeCloseTo(128 * wasm.evalPlacementPop(0.09));
    expect(render(0.09)[3].width).toBeCloseTo(128 * 0.54);

    const next = { x: 7, y: 6 };
    session.submitMove({ coord: next, tier: "low", observe: true });
    const reveal = render(0, { x: -740, y: 0 });
    expect(board.hasInteractiveHover()).toBe(true);
    expect(reveal.slice(2)).toMatchObject([
        { id: "stone_shadow" },
        { id: "stone_shadow" },
        { id: "stone_solid_white", ...BOARD_CENTER, width: 128 * 0.54 },
        { id: "stone_solid_black", ...world(next), width: 128 * wasm.evalPlacementPop(0) },
        { id: "last_move_marker", ...world(next) },
        {
            id: "board_surface_only", ...BOARD_CENTER, width: 910, height: 910, blend: "add",
            color: withAlpha(CYAN, wasm.evalCollapseFlash(0)),
        },
    ]);
    expect(render(0.16).at(-1)?.color?.a).toBeCloseTo(wasm.evalCollapseFlash(0.16));
    expect(board.hasInteractiveHover()).toBe(false);
    expect(render(0.16).at(-1)?.id).toBe("last_move_marker");
    session.requestSkipReveal();
    expect(render().slice(4)).toMatchObject([
        { id: "stone_prob_black_70" },
        { id: "stone_prob_white_70", width: 128 * 0.54 },
        { id: "last_move_marker" },
    ]);
});

//----------------------------------------------------------------------------------------------------------------------
test("the full board's second snapshot restarts the flash without replaying the placement", () => {
    const { session, render } = setupBoard();
    session.startLocal({ lowProb: 0 }, 3);
    // Paired columns avoid five in a row. Only the final high stone changes color between the two snapshots.
    for (let y = 0; y < 13; y++) {
        for (const x of [0, 2, 1, 3, 4, 6, 5, 7, 8, 10, 9, 11, 12]) {
            const last = x === 12 && y === 12;
            session.submitMove({ coord: { x, y }, tier: last ? "high" : "low", observe: last });
        }
    }
    expect(render().at(-3)).toMatchObject({ id: "stone_solid_black", width: 128 * wasm.evalPlacementPop(0) });
    render(0.16);
    expect(render(0.16).at(-1)?.id).toBe("last_move_marker");
    session.requestSkipReveal();
    expect(render().slice(-3)).toMatchObject([
        { id: "stone_solid_white", width: 128 * 0.54 },
        { id: "last_move_marker" },
        { id: "board_surface_only", color: withAlpha(CYAN, wasm.evalCollapseFlash(0)) },
    ]);
});

//----------------------------------------------------------------------------------------------------------------------
test("both winning diagonals pulse behind all ten rings, including the losing color", () => {
    const { session, board, render } = setupBoard();
    finishWithBothColors(session);
    const final = render(0, BOARD_CENTER);
    expect(board.hasInteractiveHover()).toBe(false);
    const alpha = wasm.evalWinPulse(0);
    const beams = final.filter(sprite => sprite.id === "win_line_glow");
    expect(beams).toMatchObject([
        { ...world({ x: 2, y: 2 }), rotation: Math.PI / 4, height: 64 * 0.7, color: withAlpha(AMBER, alpha) },
        { ...world({ x: 10, y: 2 }), rotation: 3 * Math.PI / 4, height: 64 * 0.7, color: withAlpha(CYAN, alpha) },
    ]);
    for (const beam of beams) expect(beam.width).toBeCloseTo(PITCH * 4 * Math.SQRT2);
    const rings = final.slice(final.indexOf(beams[1]) + 1, -2);
    expect(rings).toHaveLength(10);
    for (let y = 0; y < 5; y++) {
        expect(rings[y]).toMatchObject({
            id: "win_highlight_white", ...world({ x: y, y }), width: 128 * 0.57,
        });
        expect(rings[y + 5]).toMatchObject({
            id: "win_highlight_black", ...world({ x: 12 - y, y }), width: 128 * 0.57,
        });
    }
    expect(final.slice(-2).map(sprite => sprite.id)).toEqual(["last_move_marker", "board_surface_only"]);
    for (const elapsed of [0.8, 1.6]) {
        const pulse = render(0.8).find(sprite => sprite.id === "win_line_glow");
        expect(pulse?.color?.a).toBeCloseTo(wasm.evalWinPulse(elapsed));
    }
});
