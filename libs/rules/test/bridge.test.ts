import { expect, test } from "vitest";
import "../src/bridge";
import { Match, SplitMix64, type Outcome, type TurnResult } from "../src/index";
import referenceVectors from "./bridge-vectors.json";

//======================================================================================================================
// Protocol v1 frames
//======================================================================================================================
const bridge = globalThis.__quantumRules;

//----------------------------------------------------------------------------------------------------------------------
function stateOf(response: Uint8Array): Uint8Array {
    expect(response[0]).toBe(0);
    const length = 18 + response[1] ** 2;
    expect(response.length).toBeGreaterThanOrEqual(1 + length);
    return response.subarray(1, 1 + length);
}

//----------------------------------------------------------------------------------------------------------------------
function start(budget = 3): Uint8Array {
    return stateOf(bridge.createMatch(Uint8Array.of(5, budget, 90, 70)));
}

//----------------------------------------------------------------------------------------------------------------------
function play(state: Uint8Array, move: Uint8Array, seed = 0n): Uint8Array {
    return bridge.playTurn(state, move, Number(seed & 0xffff_ffffn), Number(seed >> 32n));
}

//----------------------------------------------------------------------------------------------------------------------
function low(index: number, observe = false): Uint8Array {
    return Uint8Array.of(index % 5, Math.floor(index / 5), 1, Number(observe));
}

//----------------------------------------------------------------------------------------------------------------------
function fill(first: number, end: number): Uint8Array {
    let state = start();
    for (let i = first; i < end; i++) state = stateOf(play(state, low(i)));
    return state;
}

//======================================================================================================================
// Validation, move errors and state transitions
//======================================================================================================================
test("version and configuration status are stable for both validation and creation", () => {
    expect(bridge.version).toBe(1);
    expect(bridge.validateConfig(Uint8Array.of(5, 1, 100, 0))).toBe(0);
    for (const [code, ...config] of [
        [1, 4, 1, 90, 70],
        [1, 20, 1, 90, 70],
        [2, 5, 0, 90, 70],
        [3, 5, 1, 70, 70],
        [3, 5, 1, 101, 70],
    ]) {
        const bytes = Uint8Array.from(config);
        expect(bridge.validateConfig(bytes)).toBe(code);
        expect(bridge.createMatch(bytes)).toEqual(Uint8Array.of(code));
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("the largest board keeps both vacancy bytes and accepts nonzero-offset views", () => {
    const config = Uint8Array.of(0xff, 19, 255, 100, 0, 0xff).subarray(1, 5);
    const initial = bridge.createMatch(config);
    expect(initial).toHaveLength(1 + 18 + 361);
    const state = stateOf(initial);
    expect([...state.subarray(0, 18)]).toEqual([19, 255, 100, 0, 0, 255, 0, 255, 0, 0, 0, 105, 1, 255, 0, 0, 0, 0]);
    const result = play(state, Uint8Array.of(18, 18, 0, 0));
    const next = stateOf(result);
    expect([...next.subarray(11, 18)]).toEqual([104, 1, 0, 18, 18, 0, 0]);
    expect(next.at(-1)).toBe(1);
    expect([...result.subarray(1 + next.length)]).toEqual([0]);
    expect(state.subarray(18).every(cell => cell === 0)).toBe(true);
});

//----------------------------------------------------------------------------------------------------------------------
test("cooldowns and budgets survive turns and rejected moves leave the input unchanged", () => {
    const black = stateOf(play(start(1), Uint8Array.of(0, 0, 0, 1)));
    const white = stateOf(play(black, Uint8Array.of(1, 0, 0, 0)));
    expect([...white.subarray(4, 9)]).toEqual([0, 0, 1, 1, 1]);
    expect([...white.subarray(18, 20)]).toEqual([1, 3]);
    const saved = white.slice();
    expect(play(white, low(25))).toEqual(Uint8Array.of(5));
    expect(play(white, low(0))).toEqual(Uint8Array.of(6));
    expect(play(white, Uint8Array.of(2, 0, 0, 0))).toEqual(Uint8Array.of(7));
    expect(play(white, low(2, true))).toEqual(Uint8Array.of(8));
    expect(white).toEqual(saved);

    const next = stateOf(play(white, low(2)));
    expect([...next.subarray(4, 9)]).toEqual([1, 0, 0, 1, 1]);
    expect([...next.subarray(18, 21)]).toEqual([1, 3, 2]);
});

//----------------------------------------------------------------------------------------------------------------------
test("active observations lead to two extra moves, automatic draw and GameOver", () => {
    const first = play(start(1), low(0, true));
    const second = play(stateOf(first), low(1, true));
    const endgame = stateOf(second);
    expect([...endgame.subarray(4, 11)]).toEqual([0, 0, 0, 0, 0, 1, 2]);
    expect([...second.subarray(44, 51)]).toEqual([1, 0, 1, 5, 0, 0, 0]);
    expect(play(endgame, low(2, true))).toEqual(Uint8Array.of(8));

    const penultimate = stateOf(play(endgame, low(2)));
    expect([...penultimate.subarray(9, 11)]).toEqual([1, 1]);
    const result = play(penultimate, low(3));
    const finished = stateOf(result);
    expect([...finished.subarray(9, 11)]).toEqual([2, 6]);
    expect([...result.subarray(44, 51)]).toEqual([1, 1, 1, 5, 6, 0, 0]);
    expect(play(finished, low(4))).toEqual(Uint8Array.of(4));
});

//----------------------------------------------------------------------------------------------------------------------
test("malformed frames and bad draws throw instead of returning a rules error", () => {
    const state = start();
    expect(() => bridge.createMatch(state)).toThrow(RangeError);
    expect(() => play(state.subarray(0, -1), low(0))).toThrow(RangeError);
    expect(() => play(state, Uint8Array.of(0, 0, 2, 0))).toThrow(RangeError);
    for (const draws of [new Uint8Array(), Uint8Array.of(100)]) {
        expect(() => bridge.playTurnWithDraws(state, low(0, true), draws)).toThrow(RangeError);
    }
    state[11]--;
    expect(() => play(state, low(0))).toThrow(RangeError);
});

//======================================================================================================================
// Seeded parity with the TypeScript rules
//======================================================================================================================
function outcomeTag(outcome: Outcome | null): number {
    if (!outcome) return 0;
    if (outcome.kind === "draw") return outcome.reason === "both_colors" ? 5 : 6;
    if (outcome.reason === "active_priority") return outcome.winner === "black" ? 3 : 4;
    return outcome.winner === "black" ? 1 : 2;
}

//----------------------------------------------------------------------------------------------------------------------
function expectSnapshots(bytes: Uint8Array, turn: TurnResult): void {
    const expected = [turn.observations.length];
    for (const { kind, triggerPlayer, boardSize, outcome, lines, colors } of turn.observations) {
        expected.push(kind === "active" ? 0 : 1, triggerPlayer === "black" ? 0 : 1, boardSize, outcomeTag(outcome));
        expected.push(lines.length % 256, Math.floor(lines.length / 256));
        for (const color of colors.flat()) expected.push(color === null ? 0 : color === "black" ? 1 : 2);
        for (const { color, start, end, len } of lines) {
            expected.push(color === "black" ? 0 : 1, start.x, start.y, end.x, end.y, len);
        }
    }
    expect([...bytes]).toEqual(expected);
}

//----------------------------------------------------------------------------------------------------------------------
function directPlay(first: number, last: number, seed: bigint) {
    const match = Match.create({ boardSize: 5 });
    const rng = new SplitMix64(seed);
    for (let i = first; i < last; i++) {
        match.play({ coord: { x: i % 5, y: Math.floor(i / 5) }, tier: "low" }, rng);
    }
    const coord = { x: last % 5, y: Math.floor(last / 5) };
    const turn = match.play({ coord, tier: "low", observe: true }, rng);
    return { match, turn };
}

//----------------------------------------------------------------------------------------------------------------------
test.each([
    0x0000_0000_0000_0000n,
    0x8000_0000_0000_0000n,
    0xffff_ffff_ffff_ffffn,
    0x0123_4567_89ab_cdefn,
])("both u32 halves of seed %s survive the bridge", seed => {
    const state = fill(2, 14);
    const result = play(state, low(14, true), seed);
    const { match, turn } = directPlay(2, 14, seed);
    const next = stateOf(result);
    expect([...next.subarray(0, 18)]).toEqual([
        5, 3, 90, 70, match.currentPlayer === "black" ? 0 : 1, 2, 0, 3, 0,
        match.phase.kind === "finished" ? 2 : 0, outcomeTag(match.outcome()), match.vacancies, 0, 0, 4, 2, 1, 1,
    ]);
    const board = match.board.flat().map(piece => piece === null ? 0 : piece.player === "black" ? 2 : 4);
    expect([...next.subarray(18)]).toEqual(board);
    expectSnapshots(result.subarray(1 + next.length), turn);
    expect(bridge.playTurn(state, low(14, true), Number(BigInt.asIntN(32, seed)), Number(seed >> 32n) | 0))
        .toEqual(result);
});

//----------------------------------------------------------------------------------------------------------------------
test("the last square can produce two independent snapshots from one continuous SplitMix64 stream", () => {
    const result = play(fill(0, 24), low(24, true), 2n);
    const { match, turn } = directPlay(0, 24, 2n);
    expect(turn.observations.map(snapshot => snapshot.kind)).toEqual(["active", "endgame_auto"]);
    expect(match.outcome()).toEqual({ kind: "win", winner: "black", reason: "single_color" });
    const finished = stateOf(result);
    expect([...finished.subarray(9, 13)]).toEqual([2, 1, 0, 0]);
    expectSnapshots(result.subarray(1 + finished.length), turn);
    expect(play(finished, low(0))).toEqual(Uint8Array.of(4));
});

//----------------------------------------------------------------------------------------------------------------------
test("a repeating draw sequence produces alternating solid rows and both colors' winning lines", () => {
    const state = fill(0, 24);
    const draws = Uint8Array.of(0, 99, 0, 99, 0);
    const active = bridge.playTurnWithDraws(state, low(24, true), draws);
    const automatic = bridge.playTurnWithDraws(state, low(24), draws);
    expect(bridge.playTurnWithDraws(state, low(24, true), draws)).toEqual(active);
    expect([...stateOf(active).subarray(9, 11)]).toEqual([2, 3]);
    expect([...stateOf(automatic).subarray(9, 11)]).toEqual([2, 5]);
    expect([...active.subarray(44, 51)]).toEqual([1, 0, 0, 5, 3, 5, 0]);
    expect([...automatic.subarray(44, 51)]).toEqual([1, 1, 0, 5, 5, 5, 0]);
    expect(active.subarray(51)).toEqual(automatic.subarray(51));
    for (let y = 0; y < 5; y++) {
        expect([...active.subarray(51 + y * 5, 56 + y * 5)]).toEqual(Array(5).fill(1 + y % 2));
        expect([...active.subarray(76 + y * 6, 82 + y * 6)]).toEqual([y % 2, 0, y, 4, y, 5]);
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("draws continue into the second snapshot on a full 19 by 19 board", () => {
    const size = 19;
    const cells = size * size;
    let state = stateOf(bridge.createMatch(Uint8Array.of(size, 255, 90, 70)));
    const draws = new Uint8Array(2 * cells);
    for (let i = 0; i < cells; i++) {
        const x = i % size;
        const y = Math.floor(i / size);
        if (i < cells - 1) state = stateOf(play(state, Uint8Array.of(x, y, 1, 0)));

        // Alternate pairs and invert every other row to avoid lines, then collapse every stone to white.
        const color = (Math.floor(x / 2) + y) % 2;
        draws[i] = i % 2 === color ? 0 : 99;
        draws[cells + i] = i % 2 === 0 ? 99 : 0;
    }

    const result = bridge.playTurnWithDraws(state, Uint8Array.of(18, 18, 1, 1), draws);
    const finished = stateOf(result);
    expect([...finished.subarray(9, 13)]).toEqual([2, 2, 0, 0]);
    const tail = result.subarray(1 + finished.length);
    expect([...tail.subarray(0, 7)]).toEqual([2, 0, 0, size, 0, 0, 0]);
    const automatic = tail.subarray(7 + cells);
    expect([...automatic.subarray(0, 6)]).toEqual([1, 0, size, 2, 96, 0]);
    expect(automatic.subarray(6, 6 + cells).every(color => color === 2)).toBe(true);
    expect(automatic).toHaveLength(6 + cells + 96 * 6);
});

//======================================================================================================================
// Cross-runtime fixtures for Zig and QuickJS-NG
//======================================================================================================================
// Embed the same JSON in Zig. Each hex seed is a u64 string and each response includes the status byte.
export { referenceVectors };

//----------------------------------------------------------------------------------------------------------------------
test.each(referenceVectors.vectors)("protocol v1 reference response for $seed", ({ seed, response }) => {
    const state = fill(2, 14);
    expect([...state]).toEqual(referenceVectors.state);
    const move = Uint8Array.from(referenceVectors.move);
    expect([...play(state, move, BigInt(seed))]).toEqual(response);
});
