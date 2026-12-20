import assert from "node:assert/strict";
import { test } from "vitest";
import {
    DEFAULT_CONFIG,
    MAX_BOARD_SIZE,
    Match,
    RulesError,
    SplitMix64,
    colorAt,
    coordAt,
    isWinningAt,
    lineContains,
    type Config,
    type Coord,
    type Move,
    type Observation,
    type Outcome,
    type Piece,
    type Placement,
    type Player,
    type Rng,
} from "../src/index";

//======================================================================================================================
// Independent observation checks
//======================================================================================================================
function coord(index: number, size: number): Coord {
    return { x: index % size, y: Math.floor(index / size) };
}

//----------------------------------------------------------------------------------------------------------------------
// A one-cell border lets all four scans use positive strides without wrapping across rows.
const stride = MAX_BOARD_SIZE + 2;

//----------------------------------------------------------------------------------------------------------------------
function pad(point: Coord): number {
    return (point.y + 1) * stride + point.x + 1;
}

//----------------------------------------------------------------------------------------------------------------------
function unpad(index: number): Coord {
    return { x: index % stride - 1, y: Math.floor(index / stride) - 1 };
}

//----------------------------------------------------------------------------------------------------------------------
function checkLines(snapshot: Observation, colors: readonly (Player | null)[]): Set<Player> {
    const winners = new Set<Player>();
    const winning = new Uint8Array(colors.length);
    let count = 0;

    // Count equal colors ending at each cell. Only the last cell of a maximal run emits a line.
    for (const step of [1, stride, stride + 1, stride - 1]) {
        const lengths = new Uint8Array(colors.length);
        for (let end = 0; end < colors.length; end++) {
            const color = colors[end];
            if (color === null) continue;
            const len = colors[end - step] === color ? lengths[end - step] + 1 : 1;
            lengths[end] = len;
            if (len < 5 || colors[end + step] === color) continue;

            const start = end - (len - 1) * step;
            const line = snapshot.lines.find(line => pad(line.start) === start && pad(line.end) === end);
            assert.ok(line, "Missing maximal winning line");
            assert.equal(line.len, len);
            assert.equal(line.color, color);
            for (let k = 0; k < len; k++) {
                const index = start + k * step;
                const point = unpad(index);
                winning[index] = 1;
                assert.deepEqual(coordAt(line, k), point);
                assert.ok(lineContains(line, point));
            }
            winners.add(color);
            count++;
        }
    }

    assert.equal(snapshot.lines.length, count);
    for (let i = 0; i < snapshot.boardSize ** 2; i++) {
        const point = coord(i, snapshot.boardSize);
        assert.equal(isWinningAt(snapshot, point), winning[pad(point)] === 1);
    }
    return winners;
}

//----------------------------------------------------------------------------------------------------------------------
function checkObservation(
    snapshot: Observation,
    config: Config,
    pieces: readonly (Piece | null)[],
    player: Player,
    active: boolean,
    draws: number[],
): Outcome | null {
    assert.equal(snapshot.triggerPlayer, player);
    assert.equal(snapshot.kind, active ? "active" : "endgame_auto");
    assert.equal(snapshot.boardSize, config.boardSize);
    const colors = Array<Player | null>(stride * stride).fill(null);
    const stones = { black: 0, white: 0 };
    for (let i = 0; i < pieces.length; i++) {
        const piece = pieces[i];
        const point = coord(i, config.boardSize);
        if (piece) {
            stones[piece.player]++;
            const draw = draws.shift();
            assert.ok(draw !== undefined, "Missing draw for an occupied cell");
            const probability = piece.tier === "high" ? config.highProb : config.lowProb;
            const other = piece.player === "black" ? "white" : "black";
            colors[pad(point)] = draw < probability ? piece.player : other;
        }
        assert.equal(colorAt(snapshot, point), colors[pad(point)]);
    }
    if (!active && stones.black + stones.white < pieces.length) {
        assert.equal(stones.black, stones.white);
    }

    const winners = checkLines(snapshot, colors);
    let outcome: Outcome | null = null;
    if (winners.size === 1) {
        const winner = winners.has("black") ? "black" : "white";
        outcome = { kind: "win", winner, reason: "single_color" };
    } else if (!active) {
        outcome = { kind: "draw", reason: winners.size === 2 ? "both_colors" : "no_lines" };
    } else if (winners.size === 2) {
        outcome = { kind: "win", winner: player, reason: "active_priority" };
    }
    assert.deepEqual(snapshot.outcome, outcome);
    return outcome;
}

//======================================================================================================================
// Reference game driven by random choices or replayed inputs
//======================================================================================================================
function playGame(config: Config, rng: SplitMix64, inputs?: readonly number[]): void {
    const game = Match.create(config);
    const size = config.boardSize;
    const area = size * size;
    const players = ["black", "white"] as const;
    const left = { black: config.observationsPerPlayer, white: config.observationsPerPlayer };
    const cooldown = { black: false, white: false };
    const pieces = Array<Piece | null>(area).fill(null);
    const points = Array.from({ length: area }, (_, i) => coord(i, size));
    const vacant = Array.from({ length: area }, (_, i) => i);
    let lastMove: Placement | null = null;
    let autoTurn = area;

    // Record exactly the draws consumed by the engine, independently of random move selection.
    const draws: number[] = [];
    const observationRng: Rng = {
        nextUintLessThan(bound) {
            assert.equal(bound, 100);
            const draw = rng.nextUintLessThan(bound);
            draws.push(draw);
            return draw;
        },
    };

    function checkState(placed: number, outcome: Outcome | null): void {
        const finished = outcome !== null;
        const player = players[(finished ? placed - 1 : placed) % 2];
        assert.equal(draws.length, 0);
        assert.deepEqual(game.config, config);
        assert.equal(game.currentPlayer, player);
        assert.equal(game.vacancies, area - placed);
        assert.deepEqual(game.lastMove, lastMove);
        assert.deepEqual(game.outcome(), outcome);
        if (finished) {
            assert.deepEqual(game.phase, { kind: "finished", outcome });
        } else if (left.black === 0 && left.white === 0) {
            assert.deepEqual(game.phase, { kind: "endgame", remaining: autoTurn - placed });
        } else {
            assert.deepEqual(game.phase, { kind: "playing" });
        }

        assert.equal(game.canObserve(), !finished && left[player] > 0);
        assert.equal(game.canPlayTier("high"), !finished && !cooldown[player]);
        assert.equal(game.canPlayTier("low"), !finished);
        for (const side of players) {
            assert.equal(game.observationsLeft(side), left[side]);
            assert.equal(game.isHighTierOnCooldown(side), cooldown[side]);
        }
        for (let i = 0; i < area; i++) {
            const expected = pieces[i];
            const piece = game.pieceAt(points[i]);
            if (expected === null) {
                assert.equal(piece, null);
            } else {
                assert.equal(piece?.player, expected.player);
                assert.equal(piece?.tier, expected.tier);
            }
            assert.equal(game.canPlaceAt(points[i]), !finished && expected === null);
        }
    }

    function reject(move: Move, code: RulesError["code"]): void {
        assert.throws(
            () => game.play(move, observationRng),
            (error: unknown) => error instanceof RulesError && error.code === code,
        );
    }

    // Replay follows Zig Smith's convention for missing or out-of-range words.
    let cursor = 0;
    function choose(min: number, max: number): number {
        if (!inputs) return min + rng.nextUintLessThan(max - min + 1);
        const word = inputs[cursor++];
        return word >= min && word <= max ? word : min;
    }

    checkState(0, null);
    const interval = 1 + rng.nextUintLessThan(64);
    for (let i = 0; i < area; i++) {
        const turn = i + 1;
        const player = players[i % 2];
        const slot = choose(0, area - turn);
        const index = vacant[slot];
        const high = choose(0, 1) === 1;
        const observe = inputs ? choose(0, 1) === 1 : choose(1, interval) === 1;
        const move: Move = {
            coord: points[index],
            tier: high && !cooldown[player] ? "high" : "low",
            observe: observe && left[player] > 0,
        };

        if (inputs) {
            if (high && cooldown[player]) {
                reject({ ...move, tier: "high" }, "HighTierOnCooldown");
            } else if (observe && left[player] === 0) {
                reject({ ...move, observe: true }, "NoObservations");
            } else if (i > 0 && choose(0, 1) === 1) {
                const occupied = vacant[area - i + choose(0, i - 1)];
                reject({ ...move, coord: points[occupied] }, "Occupied");
            } else {
                reject({ ...move, coord: { x: choose(size, 255), y: move.coord.y } }, "OutOfBounds");
            }
            checkState(i, null);
        }

        const result = game.play(move, observationRng);
        lastMove = { player, move };
        assert.deepEqual(result.placement, lastMove);
        // Keep occupied indices at the end so replay can sample both vacant and occupied cells.
        vacant[slot] = vacant[area - turn];
        vacant[area - turn] = index;
        pieces[index] = { player, tier: move.tier };
        cooldown[player] = move.tier === "high";
        if (move.observe) left[player]--;

        const exhausted = left.black === 0 && left.white === 0;
        const snapshots = result.observations;
        let outcome: Outcome | null = null;
        let count = 0;
        if (move.observe) {
            assert.ok(snapshots[count]);
            outcome = checkObservation(snapshots[count++], config, pieces, player, true, draws);
            // The first even turn strictly after exhaustion, capped by the board.
            if (exhausted) autoTurn = Math.min(area, (Math.floor(turn / 2) + 1) * 2);
        }
        if (outcome === null && turn === autoTurn) {
            if (turn < area) assert.ok(exhausted && player === "white");
            assert.ok(snapshots[count]);
            outcome = checkObservation(snapshots[count++], config, pieces, player, false, draws);
        }
        assert.equal(snapshots.length, count);
        checkState(turn, outcome);
        if (outcome) {
            reject(move, "GameOver");
            checkState(turn, outcome);
            return;
        }
    }
    assert.fail("Game still in progress after the final placement");
}

//======================================================================================================================
// Offscreen tests
//======================================================================================================================
test.each([0, 1, 2, 3])("128 random games preserve turn, board and observation invariants (batch %i)", batch => {
    const rng = new SplitMix64(0x3716_fa55_9841_fa19n + BigInt(batch));
    for (let i = 0; i < 128; i++) {
        const config = i % 2 === 0 ? DEFAULT_CONFIG : {
            boardSize: 5 + rng.nextUintLessThan(MAX_BOARD_SIZE - 4),
            observationsPerPlayer: 1 + rng.nextUintLessThan(6),
            highProb: 80 + rng.nextUintLessThan(21),
            lowProb: rng.nextUintLessThan(80),
        };
        playGame(config, rng);
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("replay the early and late fuzz examples with an illegal attempt before every placement", () => {
    playGame(
        { ...DEFAULT_CONFIG, boardSize: 7, observationsPerPlayer: 1 },
        new SplitMix64(42n),
        [0, 1, 1, 7, 0, 1, 1, 1, 0, 7, 1, 1, 3, 0, 1],
    );
    playGame(
        { ...DEFAULT_CONFIG, boardSize: 19, observationsPerPlayer: 3 },
        new SplitMix64(99n),
        [360, 0, 0, 255, 15, 1, 0, 1, 0],
    );
});

//----------------------------------------------------------------------------------------------------------------------
test("replay 128 generated inputs with rejected attempts between legal turns", () => {
    const rng = new SplitMix64(0x869d_b2b2_dba1_371fn);
    for (let i = 0; i < 128; i++) {
        const boardSize = 5 + rng.nextUintLessThan(MAX_BOARD_SIZE - 4);
        const observationsPerPlayer = 1 + rng.nextUintLessThan(8);
        const gameRng = new SplitMix64(rng.nextBigInt());
        // At most five words per move. Mix boolean choices with board indices.
        const area = boardSize ** 2;
        const inputs = Array.from({ length: 5 * area }, () =>
            rng.nextUintLessThan(2) ? rng.nextUintLessThan(area) : rng.nextUintLessThan(2),
        );
        playGame({ ...DEFAULT_CONFIG, boardSize, observationsPerPlayer }, gameRng, inputs);
    }
});
