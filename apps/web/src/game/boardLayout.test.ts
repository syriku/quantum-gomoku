import { expect, test } from "vitest";
import { coordAt, type WinningLine } from "@quantum/rules";
import { beam, BOARD_CENTER, contains, GRID_SIZE, pick, PITCH, SNAP_RADIUS, world } from "./boardLayout";

//======================================================================================================================
// Grid and radial snapping
//======================================================================================================================
test("all intersections match the scaled source pixels and round trip", () => {
    expect(GRID_SIZE).toBe(13);
    expect(world({ x: 6, y: 6 })).toEqual(BOARD_CENTER);
    for (let y = 0; y < GRID_SIZE; y++) {
        for (let x = 0; x < GRID_SIZE; x++) {
            const px = 80 + x * 72;
            const py = 80 + y * 72;
            const point = { x: -745 + px * 910 / 1024, y: -439 + py * 910 / 1024 };
            expect(world({ x, y })).toEqual(point);
            expect(pick(point)).toEqual({ x, y });
        }
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("radial snapping covers the outer intersections but excludes gaps, border and invalid points", () => {
    const topLeft = { x: 0, y: 0 };
    const bottomRight = { x: 12, y: 12 };
    const first = world(topLeft);
    const last = world(bottomRight);
    expect(pick({ x: first.x - (SNAP_RADIUS - 0.1), y: first.y })).toEqual(topLeft);
    expect(pick({ x: last.x, y: last.y + (SNAP_RADIUS - 0.1) })).toEqual(bottomRight);
    expect(pick({ x: first.x - (SNAP_RADIUS + 0.1), y: first.y })).toBeNull();
    expect(pick({ x: BOARD_CENTER.x + PITCH / 2, y: BOARD_CENTER.y })).toBeNull();
    expect(pick({ x: BOARD_CENTER.x + 25, y: BOARD_CENTER.y + 25 })).toBeNull();
    expect(contains({ x: -745, y: -439 })).toBe(true);
    expect(pick({ x: -745, y: -439 })).toBeNull();
    expect(contains({ x: 166, y: 471 })).toBe(false);
    expect(pick({ x: NaN, y: 0 })).toBeNull();
});

//======================================================================================================================
// Winning lines
//======================================================================================================================
test("horizontal, vertical and both diagonal beams span the complete maximal line", () => {
    const span = 12 * PITCH;
    const diagonal = span * Math.SQRT2;
    const tl = { x: 0, y: 0 };
    const tr = { x: 12, y: 0 };
    const br = { x: 12, y: 12 };
    const bl = { x: 0, y: 12 };
    for (const { start, end, radians, length } of [
        { start: tl, end: tr, radians: 0, length: span },
        { start: tr, end: br, radians: Math.PI / 2, length: span },
        { start: tl, end: br, radians: Math.PI / 4, length: diagonal },
        { start: tr, end: bl, radians: 3 * Math.PI / 4, length: diagonal },
    ]) {
        const line: WinningLine = { start, end, len: 13, color: "black" };
        const result = beam(line);
        expect(result.center).toEqual(world(coordAt(line, 6)));
        expect(result.length).toBeCloseTo(length, 3);
        expect(result.radians).toBeCloseTo(radians, 5);
    }

    // An even run must be centered between two intersections.
    const six = beam({ start: { x: 1, y: 4 }, end: { x: 6, y: 4 }, len: 6, color: "white" });
    const third = world({ x: 3, y: 4 });
    expect(six.center).toEqual({ x: third.x + PITCH / 2, y: third.y });
    expect(six.length).toBe(5 * PITCH);
});
