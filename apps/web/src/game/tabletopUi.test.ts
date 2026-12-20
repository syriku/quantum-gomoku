import { expect, test, vi } from "vitest";
import {
    AMBER,
    CORAL,
    CYAN,
    DISABLED,
    ELEVATED,
    GOLD,
    type InputFrame,
    MUTED,
    PRESSED,
    type RenderSurface,
    WHITE,
    withAlpha,
} from "../engine";
import { computeTabletopLayout, type Vec2 } from "./boardLayout";
import { Session } from "./session";
import { UiView } from "./uiView";
import { UiWidgets } from "./uiWidgets";

//======================================================================================================================
// Headless tabletop controls
//======================================================================================================================
const portrait = { width: 1080, height: 1440 };

//----------------------------------------------------------------------------------------------------------------------
const landscape = { width: 1440, height: 1080 };

//----------------------------------------------------------------------------------------------------------------------
function setup(camera = portrait) {
    const session = new Session();
    session.startLocal({}, 12);
    const view = new UiView("tabletop");
    const widgets = new UiWidgets();
    const layout = computeTabletopLayout(camera);

    function frame(input: Partial<InputFrame> = {}, dt = 0) {
        const surface = {
            drawSprite: vi.fn<RenderSurface["drawSprite"]>(),
            drawText: vi.fn<RenderSurface["drawText"]>(),
            getTextureSize: vi.fn<RenderSurface["getTextureSize"]>(),
        };
        widgets.begin(surface, {
            mouse: null, mouseDown: false, clicked: false,
            escape: false, high: false, low: false, toggle: false, skip: false,
            ...input,
        });
        view.frame(widgets, session, undefined, dt, camera);
        return {
            sprites: surface.drawSprite.mock.calls.map(([id, x, y, width, height, options]) => ({
                id, x, y, width, height, ...options,
            })),
            labels: surface.drawText.mock.calls,
        };
    }

    function tap(mouse: Vec2) {
        return frame({ mouse, clicked: true });
    }

    return { session, view, widgets, layout, frame, tap };
}

//======================================================================================================================
// Menu and staged placements
//======================================================================================================================
test("the tabletop menu fits its modal and switches between touch and desktop hints", () => {
    const { session, view, frame, tap } = setup();
    session.leave();
    const { labels, sprites } = frame();
    expect(sprites[0]).toMatchObject({ id: "ui_panel_modal", x: 0, y: 0, width: 640, height: 520 });
    const text = labels.map(([label]) => label);
    expect(text).toContain("TAP TO AIM - TAP AGAIN TO PLACE");
    expect(text.join(" ")).not.toMatch(/ESC|TAB\]|SPACE|LAN|QUIT/);
    for (const [label, x, y, height] of labels) {
        expect(Math.abs(x) + label.length * height * 0.3).toBeLessThan(320);
        expect(Math.abs(y) + height / 2).toBeLessThan(260);
    }
    expect(labels.find(([label]) => label === "TABLETOP")?.[4]).toEqual(CYAN);
    const [, x, y] = labels.find(([label]) => label === "DESKTOP")!;
    tap({ x, y });
    expect(view.playMode).toBe("desktop");
    expect(frame().labels.map(([label]) => label)).toContain("[SPACE] SKIP REVEAL");
});

//----------------------------------------------------------------------------------------------------------------------
test("taps retarget, keep the preview through active controls, then confirm the chosen move", () => {
    const { session, view, layout, frame, tap } = setup();
    const { board, dockOffset, revealBarOffset } = layout;
    const coord = { x: 4, y: 9 };
    tap(board.center);
    expect(view.stagedCoord).toEqual({ x: 6, y: 6 });
    tap(board.world(coord));
    tap({ x: -35, y: dockOffset });
    tap({ x: 195, y: dockOffset });
    expect(view.stagedCoord).toEqual(coord);
    expect(session.turnSeq).toBe(0);
    const armed = frame({ mouse: board.center });
    expect(armed.sprites.filter(s => s.id === "pixel")).toMatchObject([
        { x: 0, y: revealBarOffset, width: board.size * 0.78 * 0.55, height: 6, color: AMBER },
    ]);
    expect(armed.sprites.find(s => s.id === "ui_icon_eye")).toMatchObject({ x: 118, y: dockOffset, color: AMBER });
    tap(board.world(coord));
    expect(session.match.lastMove?.move).toEqual({ coord, tier: "low", observe: true });
    expect(session.state).toBe("revealing");
    expect(view.stagedCoord).toBeNull();
    expect(view.observeArmed).toBe(false);
});

//----------------------------------------------------------------------------------------------------------------------
test("tapping an occupied intersection or the frame cancels aim, while outside taps preserve it", () => {
    const { view, layout: { board }, tap } = setup();
    const coord = { x: 1, y: 8 };
    tap(board.center);
    tap(board.center);
    tap(board.world(coord));
    tap(board.center);
    expect(view.stagedCoord).toBeNull();
    tap(board.world(coord));
    tap({ x: 0, y: board.size / 2 + 10 });
    expect(view.stagedCoord).toEqual(coord);
    tap({ x: 0, y: board.size / 2 });
    expect(view.stagedCoord).toBeNull();
});

//----------------------------------------------------------------------------------------------------------------------
test("Escape cancels aim, disarms, then leaves the match", () => {
    const { session, view, frame, layout, tap } = setup();
    tap({ x: 195, y: layout.dockOffset });
    tap(layout.board.center);
    frame({ escape: true });
    expect(view.stagedCoord).toBeNull();
    expect(view.observeArmed).toBe(true);
    frame({ escape: true });
    expect(view.observeArmed).toBe(false);
    expect(session.state).toBe("playing");
    frame({ escape: true });
    expect(session.state).toBe("idle");
});

//======================================================================================================================
// Opposing controls and restart confirmation
//======================================================================================================================
test("landscape docks switch control and show each player's own cooldown", () => {
    const { view, widgets, layout, frame, tap } = setup(landscape);
    const { board, dockOffset } = layout;
    const initial = frame();
    expect(initial.sprites.filter(s => s.id === "ui_dock_bar")).toMatchObject([
        { x: -dockOffset, y: 0, rotation: Math.PI / 2, width: 740, height: 126, color: CYAN },
        { color: ELEVATED },
        { x: dockOffset, y: 0, rotation: -Math.PI / 2, width: 740, height: 126 },
        { color: DISABLED },
    ]);
    expect(initial.sprites.find(s => s.id === "stone_sym_white_70")).toMatchObject({
        x: dockOffset, y: 35, width: 82, height: 82, color: withAlpha(WHITE, 0.38),
    });
    tap({ x: dockOffset, y: 35 });
    tap({ x: dockOffset, y: -195 });
    expect(widgets.hoveredInteractive).toBe(false);
    expect(view.tier).toBe("high");
    expect(view.observeArmed).toBe(false);
    tap(board.center);
    const white = tap(board.center);
    expect(white.sprites.filter(s => s.id === "ui_icon_lock")).toMatchObject([
        { x: -dockOffset, y: -155, color: withAlpha(CORAL, 0.38) },
    ]);
    tap({ x: dockOffset, y: 35 });
    expect(view.tier).toBe("low");
    const target = board.world({ x: 7, y: 6 });
    tap(target);
    tap(target);
    const black = tap({ x: -dockOffset, y: -155 });
    expect(black.sprites.filter(s => s.id === "ui_icon_lock")).toMatchObject([{ color: CORAL }]);
    expect(widgets.hoveredInteractive).toBe(false);
    expect(view.tier).toBe("low");
});

//----------------------------------------------------------------------------------------------------------------------
test("restart expires after 2.5 seconds and accepts a second tap from either dock", () => {
    const { session, view, layout, frame, tap } = setup();
    const restart = { x: 455, y: layout.dockOffset };
    tap(layout.board.center);
    tap(restart);
    expect(view.restartConfirmRemaining).toBe(2.5);
    const armed = frame({}, 2);
    const icons = armed.sprites.filter(s => s.id === "ui_icon_restart");
    expect(icons).toMatchObject([{ color: CORAL }, { color: CORAL }]);
    frame({}, 0.5);
    expect(view.restartConfirmRemaining).toBe(0);
    tap(restart);
    expect(session.matchId).toBe(1);
    tap({ x: -455, y: -layout.dockOffset });
    expect(session.matchId).toBe(2);
    expect(view.restartConfirmRemaining).toBe(0);
    expect(view.stagedCoord).toBeNull();
});

//----------------------------------------------------------------------------------------------------------------------
test("turn changes and the opposite menu button reset shared transient state", () => {
    const { session, view, layout, tap } = setup();
    tap({ x: 455, y: layout.dockOffset });
    tap(layout.board.center);
    tap(layout.board.center);
    expect(view.restartConfirmRemaining).toBe(0);
    tap({ x: 455, y: layout.dockOffset });
    tap(layout.board.world({ x: 7, y: 6 }));
    tap({ x: 455, y: -layout.dockOffset });
    expect(session.state).toBe("idle");
    expect(view.restartConfirmRemaining).toBe(0);
    expect(view.stagedCoord).toBeNull();
});

//======================================================================================================================
// Reveal playback and results
//======================================================================================================================
test("two centered bars count down without a banner and only the board or Space skips the reveal", () => {
    const { session, view, layout, frame, tap } = setup(landscape);
    session.submitMove({ coord: { x: 6, y: 6 }, tier: "high", observe: true });
    session.tick(3);
    const { labels, sprites } = frame();
    expect(labels).toEqual([]);
    expect(sprites.some(s => s.id === "ui_panel_banner")).toBe(false);
    const edge = layout.revealBarOffset;
    const width = layout.board.size * 0.78;
    expect(sprites.filter(s => s.id === "pixel")).toMatchObject([
        { x: -edge, y: 0, rotation: Math.PI / 2, width, height: 10, color: PRESSED },
        { x: -edge, y: 0, rotation: Math.PI / 2, width: width * 0.4, height: 10, color: CYAN },
        { x: edge, y: 0, rotation: -Math.PI / 2, width, height: 10, color: PRESSED },
        { x: edge, y: 0, rotation: -Math.PI / 2, width: width * 0.4, height: 10, color: CYAN },
    ]);
    tap({ x: layout.dockOffset, y: 35 });
    expect(view.tier).toBe("high");
    expect(session.state).toBe("revealing");
    tap({ x: layout.board.size / 2, y: 0 });
    expect(session.state).toBe("playing");
    expect(view.stagedCoord).toBeNull();
    session.submitMove({ coord: { x: 7, y: 6 }, tier: "low", observe: true });
    frame({ skip: true });
    expect(session.state).toBe("playing");
});

//----------------------------------------------------------------------------------------------------------------------
test("endgame badges count down for both players before two draw docks offer immediate restart", () => {
    const { session, frame, tap, layout } = setup();
    const d = layout.dockOffset;
    session.startLocal({ observationsPerPlayer: 1 }, 3);
    for (const x of [0, 1]) {
        session.submitMove({ coord: { x, y: 0 }, tier: "low", observe: true });
        session.requestSkipReveal();
    }
    for (const remaining of [2, 1]) {
        expect(frame().labels).toEqual([
            [String(remaining), 46, d, 28, GOLD, 0],
            [String(remaining), -46, -d, 28, GOLD, Math.PI],
        ]);
        session.submitMove({ coord: { x: 4 - remaining, y: 0 }, tier: "low" });
    }
    const { labels, sprites } = frame();
    expect(labels).toEqual([["DRAW", -30, d, 48, GOLD, 0], ["DRAW", 30, -d, 48, GOLD, Math.PI]]);
    expect(sprites.filter(s => s.id === "ui_dock_bar")).toMatchObject([
        { color: CYAN }, { color: ELEVATED }, { color: CYAN }, { color: ELEVATED },
    ]);
    tap({ x: -455, y: -d });
    expect(session.matchId).toBe(2);
    expect(session.state).toBe("playing");
});

//----------------------------------------------------------------------------------------------------------------------
test("winner and loser controls leave the board clear and either player can start again immediately", () => {
    const { session, frame, tap, layout } = setup(landscape);
    session.startLocal({ lowProb: 0 }, 7);
    // White's five low stones flip to black while the scattered black stones flip to white.
    for (let x = 0; x < 5; x++) {
        session.submitMove({ coord: { x: 2 * x, y: 4 }, tier: "low" });
        session.submitMove({ coord: { x, y: 0 }, tier: "low", observe: x === 4 });
    }
    const { labels, sprites } = frame();
    const d = layout.dockOffset;
    expect(labels).toEqual([
        ["WIN", -d, -30, 48, GOLD, Math.PI / 2],
        ["LOSE", d, 30, 48, MUTED, -Math.PI / 2],
    ]);
    expect(sprites.every(s => Math.abs(s.x) - s.height / 2 > layout.board.size / 2)).toBe(true);
    expect(sprites.filter(s => s.id === "ui_dock_bar")).toMatchObject([
        { color: GOLD }, { color: ELEVATED }, {}, { color: DISABLED },
    ]);
    tap({ x: d, y: -215 });
    expect(session.state).toBe("playing");
    expect(session.matchId).toBe(2);
});
