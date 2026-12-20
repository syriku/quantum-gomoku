import { expect, test, vi } from "vitest";
import { AMBER, CYAN, DISABLED, ELEVATED, PRESSED, type RenderSurface, WHITE } from "../engine";
import type { Vec2 } from "./boardLayout";
import { UiWidgets } from "./uiWidgets";

//======================================================================================================================
// Widget transforms
//======================================================================================================================
function setup(mouse: Vec2 | null = null) {
    const widgets = new UiWidgets();
    const surface = {
        drawSprite: vi.fn<RenderSurface["drawSprite"]>(),
        drawText: vi.fn<RenderSurface["drawText"]>(),
        getTextureSize: vi.fn<RenderSurface["getTextureSize"]>(),
    };
    widgets.begin(surface, {
        mouse, mouseDown: true, clicked: true,
        escape: false, high: false, low: false, toggle: false, skip: false,
    });
    return { widgets, ...surface };
}

//----------------------------------------------------------------------------------------------------------------------
test("nested transforms compose offsets and angles and restore both after an exception", () => {
    const { widgets, drawSprite, drawText } = setup({ x: 63, y: 202 });
    widgets.withTransform(100, 200, Math.PI / 2, () => {
        expect(() => widgets.withTransform(10, 30, Math.PI / 2, () => {
            expect(widgets.button("small", 7, 8, "GO", true, CYAN)).toBe(true);
            throw new Error("draw failed");
        })).toThrow("draw failed");
        widgets.rect(7, 8, 9, 10, WHITE);
    });
    widgets.panel("modal", 7, 8);
    widgets.label("MENU", 7, 8, 20, WHITE);
    expect(drawSprite.mock.calls).toEqual([
        ["ui_btn_small", 63, 202, 136, 44, { color: CYAN, rotation: Math.PI }],
        ["ui_btn_small", 63, 202, 132, 40, { color: PRESSED, rotation: Math.PI }],
        ["pixel", 92, 207, 9, 10, { color: WHITE, rotation: Math.PI / 2 }],
        ["ui_panel_modal", 7, 8, 640, 520, { color: WHITE }],
    ]);
    expect(drawText.mock.calls).toEqual([
        ["GO", 63, 202, 25, CYAN, Math.PI],
        ["MENU", 7, 8, 20, WHITE],
    ]);
});

//----------------------------------------------------------------------------------------------------------------------
test("the dock and its badge rotate around the dock center", () => {
    const { widgets, drawSprite } = setup();
    const rotation = -Math.PI / 2;
    widgets.withTransform(640, 0, rotation, () => {
        widgets.dockBar(0, 0, 740, 126, ELEVATED, AMBER);
        widgets.pill(46, 0, 54, CYAN);
    });
    expect(drawSprite.mock.calls).toEqual([
        ["ui_dock_bar", 640, 0, 740, 126, { color: AMBER, rotation }],
        ["ui_dock_bar", 640, 0, 736, 122, { color: ELEVATED, rotation }],
        ["ui_badge_pill", 640, -46, 54, 30, { color: CYAN, rotation }],
        ["ui_badge_pill", 640, -46, 50, 26, { color: PRESSED, rotation }],
    ]);
});

//======================================================================================================================
// Local hit tests
//======================================================================================================================
test.each([
    { x: 489, y: -640, enabled: true, hit: true },
    { x: 485, y: -610, enabled: true, hit: false },
    { x: 455, y: -640, enabled: false, hit: false },
])("circle at (455, -640) with pointer at ($x, $y) and enabled=$enabled", ({ x, y, enabled, hit }) => {
    const { widgets, drawSprite } = setup({ x, y });
    widgets.withTransform(0, -640, Math.PI, () => {
        expect(widgets.circleButton(-455, 0, 68, enabled)).toBe(hit);
    });
    expect(widgets.hoveredInteractive).toBe(hit);
    const color = !enabled ? DISABLED : hit ? PRESSED : ELEVATED;
    expect(drawSprite.mock.calls[1]).toEqual([
        "ui_circle_btn", 455, -640, hit ? 64 : 65, hit ? 64 : 65, { color, rotation: Math.PI },
    ]);
});

//----------------------------------------------------------------------------------------------------------------------
test.each([
    { x: -686, y: 315, hit: true },
    { x: -687, y: 195, hit: false },
])("landscape observation button uses local bounds at ($x, $y)", ({ x, y, hit }) => {
    const { widgets, drawSprite } = setup({ x, y });
    widgets.withTransform(-640, 0, Math.PI / 2, () => {
        expect(widgets.obsButton(195, 0, 240, 92, true, AMBER)).toBe(hit);
    });
    expect(widgets.hoveredInteractive).toBe(hit);
    expect(drawSprite.mock.calls[0]).toEqual([
        "ui_obs_btn", -640, 195, 240, 92, { color: AMBER, rotation: Math.PI / 2 },
    ]);
});
