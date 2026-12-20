import { throws } from "node:assert/strict";
import { expect, test, vi } from "vitest";
import {
    colorAt,
    coordAt,
    DEFAULT_CONFIG,
    isWinningAt,
    lineContains,
    Match,
    MAX_BOARD_SIZE,
    type Move,
    observe,
    type Observation,
    type Piece,
    probabilityForTier,
    randomSeed,
    RulesError,
    SplitMix64,
    validateConfig,
    WIN_LENGTH,
} from "../src/index";

//----------------------------------------------------------------------------------------------------------------------
type TestBoard = (Piece | null)[][];

//======================================================================================================================
// Random draws
//======================================================================================================================
test("SplitMix64 produces the reference sequence and wraps the seed to 64 bits", () => {
    const expected = [0xe220a8397b1dcdafn, 0x6e789e6aa1b965f4n, 0x06c45d188009454fn, 0xf88bb8a8724c81ecn];
    for (const seed of [0n, 1n << 64n]) {
        const rng = new SplitMix64(seed);
        expect(expected.map(() => rng.nextBigInt())).toEqual(expected);
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("bounded draws reject the incomplete block and preserve all valid remainders", () => {
    const rng = new SplitMix64(0n);
    const range = 1n << 64n;
    // At bound 100 the highest 16 values would bias remainders 0 through 15.
    const draw = vi.spyOn(rng, "nextBigInt")
        .mockReturnValueOnce(range - 16n)
        .mockReturnValueOnce(range - 17n)
        .mockReturnValueOnce(range - 1n);
    expect(rng.nextUintLessThan(100)).toBe(99);
    expect(draw).toHaveBeenCalledTimes(2);
    expect(rng.nextUintLessThan(256)).toBe(255);
    expect(rng.nextUintLessThan(1)).toBe(0);
    for (const bound of [0, -1, 1.5, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1]) {
        expect(() => rng.nextUintLessThan(bound)).toThrow(RangeError);
    }
    expect(draw).toHaveBeenCalledTimes(4);
});

//----------------------------------------------------------------------------------------------------------------------
test("randomSeed requests fresh 64-bit entropy on every call", () => {
    const values = [0n, 0xffffffffffffffffn];
    let index = 0;
    vi.stubGlobal("crypto", {
        getRandomValues(buffer: BigUint64Array) {
            buffer[0] = values[index++];
            return buffer;
        },
    });
    try {
        expect([randomSeed(), randomSeed()]).toEqual(values);
    } finally {
        vi.unstubAllGlobals();
    }
});

//======================================================================================================================
// Configuration and move legality
//======================================================================================================================
function expectRulesError(action: () => unknown, code: RulesError["code"]): void {
    throws(action, error => error instanceof RulesError && error.code === code, code);
}

//----------------------------------------------------------------------------------------------------------------------
test("defaults and both ends of the supported configuration range", () => {
    validateConfig(DEFAULT_CONFIG);
    expect(Match.create().config).toEqual({ boardSize: 13, observationsPerPlayer: 3, highProb: 90, lowProb: 70 });
    expect(probabilityForTier(DEFAULT_CONFIG, "high")).toBe(90);
    expect(probabilityForTier(DEFAULT_CONFIG, "low")).toBe(70);
    expect(WIN_LENGTH).toBe(5);
    expect(MAX_BOARD_SIZE).toBe(19);

    const small = Match.create({ boardSize: 5, observationsPerPlayer: 1, highProb: 100, lowProb: 0 });
    expect(small.vacancies).toBe(25);
    expect(small.observationsLeft("black")).toBe(1);
    const large = Match.create({ boardSize: 19, observationsPerPlayer: 255 });
    expect(large.observationsLeft("white")).toBe(255);
    expect(large.canPlaceAt({ x: 18, y: 18 })).toBe(true);
    expect(large.canPlaceAt({ x: 19, y: 0 })).toBe(false);
});

//----------------------------------------------------------------------------------------------------------------------
test("board sizes, observation budgets and percentages must be whole numbers in range", () => {
    for (const boardSize of [0, 4, 5.5, 20, 255, NaN]) {
        expectRulesError(() => Match.create({ boardSize }), "InvalidBoardSize");
    }
    for (const observationsPerPlayer of [-1, 0, 1.5, 256, NaN]) {
        expectRulesError(() => Match.create({ observationsPerPlayer }), "InvalidObservationCount");
    }
    for (const config of [
        { highProb: 101 },
        { highProb: 70 },
        { highProb: 90.5 },
        { lowProb: 91 },
        { lowProb: -1 },
        { lowProb: 1.5 },
        { lowProb: NaN },
    ]) {
        expectRulesError(() => Match.create(config), "InvalidProbabilities");
    }
});

//----------------------------------------------------------------------------------------------------------------------
function matchState(game: Match) {
    return structuredClone({
        board: game.board,
        vacancies: game.vacancies,
        currentPlayer: game.currentPlayer,
        lastMove: game.lastMove,
        phase: game.phase,
        observations: [game.observationsLeft("black"), game.observationsLeft("white")],
        cooldowns: [game.isHighTierOnCooldown("black"), game.isHighTierOnCooldown("white")],
    });
}

//----------------------------------------------------------------------------------------------------------------------
function expectIllegal(game: Match, move: Move, code: RulesError["code"]): void {
    const before = matchState(game);
    const rng = { nextUintLessThan: vi.fn(() => 0) };
    expectRulesError(() => game.play(move, rng), code);
    expect(rng.nextUintLessThan).not.toHaveBeenCalled();
    expect(matchState(game)).toEqual(before);
}

//----------------------------------------------------------------------------------------------------------------------
test("illegal moves leave the board, history, player state and random stream untouched", () => {
    const game = Match.create({ boardSize: 5, observationsPerPlayer: 1 });
    const rng = new SplitMix64(42n);
    expect(game.currentPlayer).toBe("black");
    expect(game.lastMove).toBeNull();
    expect(game.outcome()).toBeNull();
    expect(game.canPlayTier("high")).toBe(true);
    expect(game.canPlayTier("low")).toBe(true);
    expect(game.canObserve()).toBe(true);

    const first: Move = { coord: { x: 4, y: 4 }, tier: "high", observe: true };
    const placed = game.play(first, rng);
    expect(placed.placement).toEqual({ player: "black", move: first });
    expect(game.lastMove).toEqual(placed.placement);
    expect(game.observationsLeft("black")).toBe(0);
    expect(game.observationsLeft("white")).toBe(1);
    expect(game.canPlaceAt(first.coord)).toBe(false);
    expect(game.canPlayTier("high")).toBe(true);
    expect(game.canObserve()).toBe(true);

    game.play({ coord: { x: 0, y: 0 }, tier: "high" }, rng);
    expect(game.canPlayTier("high")).toBe(false);
    expect(game.canObserve()).toBe(false);
    expect(game.isHighTierOnCooldown("black")).toBe(true);
    expect(game.isHighTierOnCooldown("white")).toBe(true);

    for (const coord of [
        { x: 5, y: 0 },
        { x: 0, y: 255 },
        { x: -1, y: 0 },
        { x: 0, y: -1 },
        { x: 1.5, y: 0 },
        { x: 0, y: NaN },
    ]) {
        expect(game.canPlaceAt(coord)).toBe(false);
        expect(game.pieceAt(coord)).toBeNull();
        expectIllegal(game, { coord, tier: "low" }, "OutOfBounds");
    }
    const valid = { x: 1, y: 1 };
    expectIllegal(game, { coord: first.coord, tier: "low" }, "Occupied");
    expectIllegal(game, { coord: valid, tier: "high" }, "HighTierOnCooldown");
    expectIllegal(game, { coord: valid, tier: "low", observe: true }, "NoObservations");

    // When several checks fail, occupancy takes precedence over cooldown, then the observation budget.
    expectIllegal(game, { coord: first.coord, tier: "high", observe: true }, "Occupied");
    expectIllegal(game, { coord: valid, tier: "high", observe: true }, "HighTierOnCooldown");

    game.play({ coord: valid, tier: "low" }, rng);
    expect(game.canPlayTier("high")).toBe(false);
    expect(game.canObserve()).toBe(true);
    game.play({ coord: { x: 2, y: 2 }, tier: "low" }, rng);
    expect(game.canPlayTier("high")).toBe(true);
    expect(game.canPlayTier("low")).toBe(true);
    expect(game.canObserve()).toBe(false);
    expect(game.phase).toEqual({ kind: "playing" });
    game.play({ coord: { x: 3, y: 3 }, tier: "high" }, rng);
});

//----------------------------------------------------------------------------------------------------------------------
test("a match copies its configuration and the coordinates recorded in turn history", () => {
    const config = { boardSize: 5 };
    const game = Match.create(config);
    const coord = { x: 4, y: 3 };
    const turn = game.play({ coord, tier: "low" }, new SplitMix64(1n));
    config.boardSize = 6;
    coord.x = 0;

    expect(game.config.boardSize).toBe(5);
    expect(game.lastMove).toEqual({
        player: "black",
        move: { coord: { x: 4, y: 3 }, tier: "low", observe: false },
    });
    expect(turn.placement).toEqual(game.lastMove);
});

//======================================================================================================================
// Active observation and independent probability states
//======================================================================================================================
test.each([
    { caller: "black", lowProb: 0, winner: "white" },
    { caller: "white", lowProb: 0, winner: "black" },
    { caller: "black", lowProb: 70, winner: "black" },
    { caller: "white", lowProb: 70, winner: "white" },
] as const)("$caller observes an existing line and $winner wins", ({ caller, lowProb, winner }) => {
    const game = Match.create({ highProb: 100, lowProb });
    const rng = { nextUintLessThan: vi.fn(() => 0) };
    const lastTurn = caller === "black" ? 11 : 12;
    for (let i = 0; i < lastTurn - 1; i++) {
        const x = Math.floor(i / 2);
        const y = game.currentPlayer === caller ? 0 : 3 + x % 2;
        const turn = game.play({ coord: { x, y }, tier: "low" }, rng);
        expect(turn.observations).toHaveLength(0);
        expect(game.phase.kind).toBe("playing");
        expect(game.outcome()).toBeNull();
    }
    expect(rng.nextUintLessThan).not.toHaveBeenCalled();

    const end = { x: 5, y: 0 };
    const turn = game.play({ coord: end, tier: "low", observe: true }, rng);
    expect(turn.observations).toHaveLength(1);
    expect(rng.nextUintLessThan).toHaveBeenCalledTimes(lastTurn);
    const [snapshot] = turn.observations;
    expect(snapshot.kind).toBe("active");
    expect(snapshot.triggerPlayer).toBe(caller);
    expect(snapshot.lines).toEqual([{ color: winner, start: { x: 0, y: 0 }, end, len: 6 }]);
    expect(colorAt(snapshot, end)).toBe(winner);
    expect(game.pieceAt(end)?.player).toBe(caller);
    expect(game.outcome()).toEqual({ kind: "win", winner, reason: "single_color" });
    expect(snapshot.outcome).toEqual(game.outcome());
    expect(game.currentPlayer).toBe(caller);

    const empty = { x: 12, y: 12 };
    expect(game.canPlaceAt(empty)).toBe(false);
    expect(game.canObserve()).toBe(false);
    expect(game.canPlayTier("low")).toBe(false);
    expectIllegal(game, { coord: empty, tier: "low" }, "GameOver");
});

//----------------------------------------------------------------------------------------------------------------------
test("observations independently redraw occupied cells in row-major order and preserve earlier snapshots", () => {
    const game = Match.create({ highProb: 90, lowProb: 24 });
    const a = { x: 6, y: 6 };
    const b = { x: 12, y: 2 };
    const c = { x: 0, y: 2 };
    // Draw a, then b/a exactly at their thresholds, then c/b/a.
    const rolls = [89, 24, 90, 0, 99, 0];
    let used = 0;
    const rng = {
        nextUintLessThan(bound: number) {
            expect(bound).toBe(100);
            return rolls[used++];
        },
    };
    const [first] = game.play({ coord: a, tier: "high", observe: true }, rng).observations;
    const [second] = game.play({ coord: b, tier: "low", observe: true }, rng).observations;
    const [third] = game.play({ coord: c, tier: "low", observe: true }, rng).observations;
    expect(used).toBe(rolls.length);
    expect(colorAt(first, a)).toBe("black");
    expect(colorAt(first, b)).toBeNull();
    expect(colorAt(second, a)).toBe("white");
    expect(colorAt(second, b)).toBe("black");
    expect(colorAt(second, c)).toBeNull();
    expect(second.outcome).toBeNull();
    expect(colorAt(third, c)).toBe("black");
    expect(colorAt(third, b)).toBe("black");
    expect(colorAt(third, a)).toBe("black");
    expect(game.pieceAt(a)).toEqual({ player: "black", tier: "high" });
    expect(game.pieceAt(b)).toEqual({ player: "white", tier: "low" });
});

//----------------------------------------------------------------------------------------------------------------------
function emptyBoard(size: number): TestBoard {
    return Array.from({ length: size }, () => Array<Piece | null>(size).fill(null));
}

//----------------------------------------------------------------------------------------------------------------------
test("both tiers of both players match their configured black frequencies", () => {
    const board = emptyBoard(DEFAULT_CONFIG.boardSize);
    board[0][0] = { player: "black", tier: "high" };
    board[0][1] = { player: "black", tier: "low" };
    board[0][2] = { player: "white", tier: "high" };
    board[0][3] = { player: "white", tier: "low" };
    const rng = new SplitMix64(0x71e2n);
    const samples = 20_000;
    for (const config of [DEFAULT_CONFIG, { ...DEFAULT_CONFIG, highProb: 83, lowProb: 58 }]) {
        const black = [0, 0, 0, 0];
        for (let i = 0; i < samples; i++) {
            const snapshot = observe(board, config, "active", "black", rng);
            for (let x = 0; x < black.length; x++) {
                if (colorAt(snapshot, { x, y: 0 }) === "black") black[x]++;
            }
        }
        const { highProb, lowProb } = config;
        const expected = [highProb, lowProb, 100 - highProb, 100 - lowProb];
        for (let x = 0; x < black.length; x++) {
            const target = expected[x] * samples / 100;
            expect(Math.abs(black[x] - target)).toBeLessThanOrEqual(samples / 50);
        }
    }
});

//======================================================================================================================
// Winning geometry on a deterministic board
//======================================================================================================================
function inspectBoard(board: TestBoard): Observation {
    const config = { ...DEFAULT_CONFIG, boardSize: 19, highProb: 100 };
    return observe(board, config, "active", "white", new SplitMix64(0n));
}

//----------------------------------------------------------------------------------------------------------------------
test("four crossing lines include both diagonals, maximal overlines and shared highlights", () => {
    const board = emptyBoard(19);
    const black: Piece = { player: "black", tier: "high" };
    board[9].fill(black);
    for (let y = 6; y <= 12; y++) board[y][9] = black;
    for (let y = 7; y <= 11; y++) {
        board[y][y] = black;
        board[y][18 - y] = black;
    }
    board[0][0] = { player: "white", tier: "high" };

    const snapshot = inspectBoard(board);
    expect(snapshot.lines).toEqual([
        { color: "black", start: { x: 9, y: 6 }, end: { x: 9, y: 12 }, len: 7 },
        { color: "black", start: { x: 7, y: 7 }, end: { x: 11, y: 11 }, len: 5 },
        { color: "black", start: { x: 11, y: 7 }, end: { x: 7, y: 11 }, len: 5 },
        { color: "black", start: { x: 0, y: 9 }, end: { x: 18, y: 9 }, len: 19 },
    ]);
    const center = { x: 9, y: 9 };
    for (const line of snapshot.lines) {
        expect(coordAt(line, Math.floor(line.len / 2))).toEqual(center);
        expect(() => coordAt(line, line.len)).toThrow(RangeError);
        expect(() => coordAt(line, -1)).toThrow(RangeError);
        expect(lineContains(line, center)).toBe(true);
        expect(lineContains(line, { x: 255, y: 9 })).toBe(false);
    }
    expect(isWinningAt(snapshot, center)).toBe(true);
    expect(isWinningAt(snapshot, { x: 0, y: 0 })).toBe(false);
    expect(isWinningAt(snapshot, { x: 6, y: 6 })).toBe(false);
    expect(colorAt(snapshot, { x: 19, y: 9 })).toBeNull();
    expect(snapshot.outcome).toEqual({ kind: "win", winner: "black", reason: "single_color" });
});

//----------------------------------------------------------------------------------------------------------------------
test("opposite colors and empty cells break runs, including two groups of four", () => {
    const board = emptyBoard(19);
    const black: Piece = { player: "black", tier: "high" };
    board[0].fill(black, 0, 5);
    board[0].fill({ player: "white", tier: "high" }, 5, 10);
    board[0].fill(black, 10, 14);
    board[0].fill(black, 15, 19);
    const snapshot = inspectBoard(board);
    expect(snapshot.lines).toHaveLength(2);
    for (let x = 0; x < 19; x++) {
        expect(isWinningAt(snapshot, { x, y: 0 })).toBe(x < 10);
    }
    expect(snapshot.outcome).toEqual({ kind: "win", winner: "white", reason: "active_priority" });
});

//----------------------------------------------------------------------------------------------------------------------
test("dense 19 by 19 observations preserve every disjoint line in each direction", () => {
    const board = emptyBoard(19);
    for (const row of board) {
        for (let x = 0; x < row.length; x++) {
            row[x] = { player: Math.floor(x / 5) % 2 === 0 ? "black" : "white", tier: "high" };
        }
    }
    const snapshot = inspectBoard(board);
    // Nineteen verticals, three full stripes per row and fifteen starts per stripe on each diagonal.
    expect(snapshot.lines).toHaveLength(19 + 3 * 19 + 2 * 3 * 15);
});
