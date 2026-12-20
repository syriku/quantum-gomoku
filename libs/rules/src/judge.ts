import type { Rng } from "./rng";
import {
    type Board,
    type Config,
    type Coord,
    type Outcome,
    type Player,
    WIN_LENGTH,
    inBounds,
    otherPlayer,
    probabilityForTier,
} from "./types";

//======================================================================================================================
// Observation snapshots
//======================================================================================================================
export type ObservationKind = "active" | "endgame_auto";

//----------------------------------------------------------------------------------------------------------------------
/** Horizontal lines run left to right. All other lines run top to bottom. */
export interface WinningLine {
    readonly color: Player;
    readonly start: Coord;
    readonly end: Coord;
    readonly len: number;
}

//----------------------------------------------------------------------------------------------------------------------
export function coordAt(line: WinningLine, i: number): Coord {
    if (!Number.isInteger(i) || i < 0 || i >= line.len) {
        throw new RangeError("Index outside winning line");
    }
    const { start, end } = line;
    return {
        x: start.x + i * Math.sign(end.x - start.x),
        y: start.y + i * Math.sign(end.y - start.y),
    };
}

//----------------------------------------------------------------------------------------------------------------------
export function lineContains(line: WinningLine, coord: Coord): boolean {
    const { start, end } = line;
    const i = start.y === end.y ? coord.x - start.x : coord.y - start.y;
    if (!Number.isInteger(i) || i < 0 || i >= line.len) return false;
    const point = coordAt(line, i);
    return point.x === coord.x && point.y === coord.y;
}

//----------------------------------------------------------------------------------------------------------------------
/** A snapshot owns the collapsed colors and every maximal line, including those of the losing color. */
export interface Observation {
    readonly kind: ObservationKind;
    readonly triggerPlayer: Player;
    readonly boardSize: number;
    readonly outcome: Outcome | null;
    readonly colors: ReadonlyArray<ReadonlyArray<Player | null>>;
    readonly lines: readonly WinningLine[];
}

//----------------------------------------------------------------------------------------------------------------------
export function colorAt(observation: Observation, coord: Coord): Player | null {
    return inBounds(coord, observation.boardSize) ? observation.colors[coord.y][coord.x] : null;
}

//----------------------------------------------------------------------------------------------------------------------
export function isWinningAt(observation: Observation, coord: Coord): boolean {
    return observation.lines.some(line => lineContains(line, coord));
}

//======================================================================================================================
// Independent collapse and adjudication
//======================================================================================================================
export function observe(
    board: Board,
    config: Config,
    kind: ObservationKind,
    triggerPlayer: Player,
    rng: Rng,
): Observation {
    const { boardSize } = config;
    const colors: (Player | null)[][] = [];

    // Draw once per occupied cell in row-major order, independent of placement order.
    for (let y = 0; y < boardSize; y++) {
        const row = new Array<Player | null>(boardSize).fill(null);
        for (let x = 0; x < boardSize; x++) {
            const piece = board[y][x];
            if (piece === null) continue;
            const keep = rng.nextUintLessThan(100) < probabilityForTier(config, piece.tier);
            row[x] = keep ? piece.player : otherPlayer(piece.player);
        }
        colors.push(row);
    }

    const lines = findLines(colors);
    const outcome = adjudicate(lines, kind, triggerPlayer);
    return { kind, triggerPlayer, boardSize, outcome, colors, lines };
}

//----------------------------------------------------------------------------------------------------------------------
function adjudicate(lines: readonly WinningLine[], kind: ObservationKind, trigger: Player): Outcome | null {
    if (lines.length === 0) {
        return kind === "active" ? null : { kind: "draw", reason: "no_lines" };
    }
    const color = lines[0].color;
    if (lines.some(line => line.color !== color)) {
        return kind === "active"
            ? { kind: "win", winner: trigger, reason: "active_priority" }
            : { kind: "draw", reason: "both_colors" };
    }
    return { kind: "win", winner: color, reason: "single_color" };
}

//======================================================================================================================
// Maximal runs
//======================================================================================================================
const directions = [
    [1, 0],
    [0, 1],
    [1, 1],
    [-1, 1],
] as const;

//----------------------------------------------------------------------------------------------------------------------
function findLines(colors: Observation["colors"]): WinningLine[] {
    const lines: WinningLine[] = [];
    for (let y = 0; y < colors.length; y++) {
        for (let x = 0; x < colors[y].length; x++) {
            const color = colors[y][x];
            if (color === null) continue;

            for (const [dx, dy] of directions) {
                // Only the first cell of a run can emit it, however long it is.
                if (colors[y - dy]?.[x - dx] === color) continue;
                let len = 1;
                while (colors[y + len * dy]?.[x + len * dx] === color) {
                    len++;
                }
                if (len < WIN_LENGTH) continue;
                const end = { x: x + (len - 1) * dx, y: y + (len - 1) * dy };
                lines.push({ color, start: { x, y }, end, len });
            }
        }
    }
    return lines;
}
