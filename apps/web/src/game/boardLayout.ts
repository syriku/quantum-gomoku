import type { CameraSize } from "../engine";
import { type Coord, inBounds, type WinningLine } from "@quantum/rules";

//======================================================================================================================
// Board geometry in camera space
//======================================================================================================================
export interface Vec2 {
    readonly x: number;
    readonly y: number;
}

//----------------------------------------------------------------------------------------------------------------------
export const GRID_SIZE = 13;

//----------------------------------------------------------------------------------------------------------------------
export interface Beam {
    readonly center: Vec2;
    readonly length: number;
    readonly radians: number;
}

//----------------------------------------------------------------------------------------------------------------------
export interface BoardGeometry {
    readonly center: Vec2;
    readonly size: number;
    readonly scale: number;
    readonly pitch: number;
    readonly snapRadius: number;
    readonly stoneSize: number;
    readonly reticleSize: number;
    readonly markerSize: number;

    world(coord: Coord): Vec2;
    contains(point: Vec2): boolean;
    pick(point: Vec2): Coord | null;
    beam(line: WinningLine): Beam;
}

//----------------------------------------------------------------------------------------------------------------------
export function createBoardGeometry(center: Vec2, size: number): BoardGeometry {
    const scale = size / 1024;
    const pitch = 72 * scale;
    const snapRadius = pitch * 0.48;
    const inset = size / 2 - 80 * scale;
    const origin = { x: center.x - inset, y: center.y - inset };

    function world(coord: Coord): Vec2 {
        return { x: origin.x + coord.x * pitch, y: origin.y + coord.y * pitch };
    }

    // Clicks on the wooden frame also skip reveals.
    function contains(point: Vec2): boolean {
        return Math.abs(point.x - center.x) <= size / 2 && Math.abs(point.y - center.y) <= size / 2;
    }

    function pick(point: Vec2): Coord | null {
        if (!contains(point)) return null;

        // Match the single-precision camera coordinates passed to the WASM picker.
        const px = Math.fround(point.x);
        const py = Math.fround(point.y);
        const coord = {
            x: Math.floor((px - origin.x) / pitch + 0.5),
            y: Math.floor((py - origin.y) / pitch + 0.5),
        };
        if (!inBounds(coord, GRID_SIZE)) return null;

        const intersection = world(coord);
        const dx = px - intersection.x;
        const dy = py - intersection.y;
        return dx * dx + dy * dy <= snapRadius * snapRadius ? coord : null;
    }

    function beam(line: WinningLine): Beam {
        const start = world(line.start);
        const end = world(line.end);
        const dx = end.x - start.x;
        const dy = end.y - start.y;
        return {
            center: { x: start.x + dx / 2, y: start.y + dy / 2 },
            length: Math.hypot(dx, dy),
            radians: Math.atan2(dy, dx),
        };
    }

    const ratio = size / BOARD_SIZE;
    return {
        center, size, scale, pitch, snapRadius,
        stoneSize: 128 * 0.54 * ratio,
        reticleSize: 128 * 0.60 * ratio,
        markerSize: 128 * 0.57 * ratio,
        world, contains, pick, beam,
    };
}

//======================================================================================================================
// Desktop board
//======================================================================================================================
export const BOARD_CENTER: Vec2 = Object.freeze({ x: -290, y: 16 });

//----------------------------------------------------------------------------------------------------------------------
export const BOARD_SIZE = 910;

//----------------------------------------------------------------------------------------------------------------------
export const DESKTOP_BOARD_GEOMETRY = createBoardGeometry(BOARD_CENTER, BOARD_SIZE);

//----------------------------------------------------------------------------------------------------------------------
export const {
    scale: BOARD_SCALE, pitch: PITCH, snapRadius: SNAP_RADIUS, world, contains, pick, beam,
} = DESKTOP_BOARD_GEOMETRY;

//======================================================================================================================
// Tabletop board and player docks
//======================================================================================================================
export interface Dock extends Vec2 {
    readonly rotation: number;
}

//----------------------------------------------------------------------------------------------------------------------
export interface TabletopLayout {
    readonly portrait: boolean;
    readonly board: BoardGeometry;
    readonly dockOffset: number;
    readonly revealBarOffset: number;
    readonly blackDock: Dock;
    readonly whiteDock: Dock;
}

//----------------------------------------------------------------------------------------------------------------------
export function computeTabletopLayout(camera: CameraSize): TabletopLayout {
    const portrait = camera.width < camera.height;
    const longSide = portrait ? camera.height : camera.width;
    const boardSize = Math.max(640, Math.min(1010, longSide - 340));
    const board = createBoardGeometry({ x: 0, y: 0 }, boardSize);
    const dockOffset = Math.max(boardSize / 2 + 86, Math.min(boardSize / 2 + 135, longSide / 2 - 86));
    return {
        portrait, board, dockOffset,
        revealBarOffset: boardSize / 2 + 22,
        blackDock: portrait
            ? { x: 0, y: dockOffset, rotation: 0 }
            : { x: -dockOffset, y: 0, rotation: Math.PI / 2 },
        whiteDock: portrait
            ? { x: 0, y: -dockOffset, rotation: Math.PI }
            : { x: dockOffset, y: 0, rotation: -Math.PI / 2 },
    };
}
