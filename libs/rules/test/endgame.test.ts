import { expect, test } from "vitest";
import { Match, colorAt, otherPlayer, type Coord, type Player, type Tier, type TurnResult } from "../src/index";

//======================================================================================================================
// Scripted observations on a board filled in row-major order
//======================================================================================================================
const linePatterns = ["black", "white", "both_colors"] as const;

//----------------------------------------------------------------------------------------------------------------------
type Pattern = (typeof linePatterns)[number] | "no_lines";

//----------------------------------------------------------------------------------------------------------------------
interface Script {
    tier?: Tier;
    active?: Pattern;
    auto?: Pattern;
}

//----------------------------------------------------------------------------------------------------------------------
function coord(index: number, size: number): Coord {
    return { x: index % size, y: Math.floor(index / size) };
}

//----------------------------------------------------------------------------------------------------------------------
function owner(index: number): Player {
    return index % 2 === 0 ? "black" : "white";
}

//----------------------------------------------------------------------------------------------------------------------
function color(pattern: Pattern, index: number, size: number): Player {
    if (pattern === "both_colors") return owner(index);
    if (pattern !== "no_lines") return pattern;

    // Alternate pairs in each row and invert every other row.
    const { x, y } = coord(index, size);
    return (Math.floor(x / 2) + y) % 2 === 0 ? "black" : "white";
}

//----------------------------------------------------------------------------------------------------------------------
function play(game: Match, turn: number, { tier = "low", active, auto }: Script = {}): TurnResult {
    const size = game.config.boardSize;
    const patterns = [active, auto].filter(pattern => pattern !== undefined);
    const move = { coord: coord(turn - 1, size), tier, observe: active !== undefined };
    let used = 0;
    const result = game.play(move, {
        nextUintLessThan(bound) {
            expect(bound).toBe(100);
            const index = used % turn;
            const pattern = patterns[Math.floor(used / turn)];
            used++;
            // Both tiers keep their owner at 50 and switch at 97.
            return color(pattern, index, size) === owner(index) ? 50 : 97;
        },
    });

    expect(result.observations).toHaveLength(patterns.length);
    expect(used).toBe(turn * patterns.length);
    for (const [i, snapshot] of result.observations.entries()) {
        const isActive = active !== undefined && i === 0;
        expect(snapshot.kind).toBe(isActive ? "active" : "endgame_auto");
        expect(snapshot.triggerPlayer).toBe(owner(turn - 1));
        if (!isActive) expect(game.phase.kind).toBe("finished");
        for (let index = 0; index < turn; index++) {
            expect(colorAt(snapshot, coord(index, size))).toBe(color(patterns[i], index, size));
        }
        expect(snapshot.outcome).toEqual(i === patterns.length - 1 ? game.outcome() : null);
    }
    return result;
}

//----------------------------------------------------------------------------------------------------------------------
function beforeSixth(turn: number): Match {
    const game = Match.create();
    // Leave one chance for the caller and put the opponent on cooldown just before the sixth observation.
    const fifth = turn % 2 === 0 ? 5 : 6;
    for (let i = 1; i < turn; i++) {
        play(game, i, {
            tier: i === turn - 1 ? "high" : "low",
            active: i <= 4 || i === fifth ? "no_lines" : undefined,
        });
    }
    expect(game.phase.kind).toBe("playing");
    expect(game.observationsLeft(game.currentPlayer)).toBe(1);
    expect(game.observationsLeft(otherPlayer(game.currentPlayer))).toBe(0);
    return game;
}

//======================================================================================================================
// Last active observation and extra turns
//======================================================================================================================
function expectCooldown(game: Match, turn: number): void {
    expect(game.canPlayTier("high")).toBe(false);
    expect(() => play(game, turn, { tier: "high" })).toThrow(
        expect.objectContaining({ code: "HighTierOnCooldown" }),
    );
}

//----------------------------------------------------------------------------------------------------------------------
test("black spends the last chance and white has one extra turn with cooldown intact", () => {
    const game = beforeSixth(7);
    play(game, 7, { tier: "high", active: "no_lines" });
    expect(game.phase).toEqual({ kind: "endgame", remaining: 1 });
    expect(game.currentPlayer).toBe("white");
    expect(game.canObserve()).toBe(false);
    expect(() => play(game, 8, { active: "black" })).toThrow(
        expect.objectContaining({ code: "NoObservations" }),
    );
    expectCooldown(game, 8);

    play(game, 8, { auto: "no_lines" });
    expect(game.outcome()).toEqual({ kind: "draw", reason: "no_lines" });
});

//----------------------------------------------------------------------------------------------------------------------
test.each(linePatterns)("white spends the last chance and two extra turns lead to %s", pattern => {
    const game = beforeSixth(64);
    play(game, 64, { tier: "high", active: "no_lines" });
    expect(game.phase).toEqual({ kind: "endgame", remaining: 2 });
    expect(game.currentPlayer).toBe("black");
    expect(game.canObserve()).toBe(false);
    expectCooldown(game, 65);

    play(game, 65);
    expect(game.phase).toEqual({ kind: "endgame", remaining: 1 });
    expect(game.currentPlayer).toBe("white");
    expectCooldown(game, 66);

    play(game, 66, { auto: pattern });
    if (pattern === "both_colors") {
        expect(game.outcome()).toEqual({ kind: "draw", reason: "both_colors" });
    } else {
        expect(game.outcome()).toEqual({ kind: "win", winner: pattern, reason: "single_color" });
    }
});

//======================================================================================================================
// Full board and competing triggers
//======================================================================================================================
test.each([168, 169])("a decisive sixth observation on turn %i wins before automatic triggers", turn => {
    for (const pattern of linePatterns) {
        const game = beforeSixth(turn);
        const caller = game.currentPlayer;
        play(game, turn, { active: pattern });
        if (pattern === "both_colors") {
            expect(game.outcome()).toEqual({ kind: "win", winner: caller, reason: "active_priority" });
        } else {
            expect(game.outcome()).toEqual({ kind: "win", winner: pattern, reason: "single_color" });
        }
    }
});

//----------------------------------------------------------------------------------------------------------------------
test("turn 168 leaves just one extra turn after white spends the last chance", () => {
    const game = beforeSixth(168);
    play(game, 168, { active: "no_lines" });
    expect(game.phase).toEqual({ kind: "endgame", remaining: 1 });
    expect(game.currentPlayer).toBe("black");
    play(game, 169, { auto: "both_colors" });
    expect(game.outcome()).toEqual({ kind: "draw", reason: "both_colors" });
});

//----------------------------------------------------------------------------------------------------------------------
test.each([false, true])("a full board settles with unused chances (active observation %s)", active => {
    const game = Match.create();
    for (let turn = 1; turn < 169; turn++) play(game, turn);
    if (active) {
        play(game, 169, { active: "no_lines", auto: "white" });
        expect(game.outcome()).toEqual({ kind: "win", winner: "white", reason: "single_color" });
    } else {
        play(game, 169, { auto: "no_lines" });
        expect(game.outcome()).toEqual({ kind: "draw", reason: "no_lines" });
    }
    expect(game.observationsLeft("black")).toBe(active ? 2 : 3);
    expect(game.observationsLeft("white")).toBe(3);
});

//----------------------------------------------------------------------------------------------------------------------
test("an unresolved sixth observation on turn 169 returns two independent snapshots in order", () => {
    const game = beforeSixth(169);
    const { observations } = play(game, 169, { active: "no_lines", auto: "both_colors" });
    expect(observations[0].lines).toHaveLength(0);
    // A full checkerboard has 17 diagonals of length 5 through 13 in each direction.
    expect(observations[1].lines).toHaveLength(34);
    expect(game.outcome()).toEqual({ kind: "draw", reason: "both_colors" });
    expect(game.observationsLeft("black")).toBe(0);
    expect(game.observationsLeft("white")).toBe(0);
});

//----------------------------------------------------------------------------------------------------------------------
test("white exhausts a custom budget on the final cell of an even board", () => {
    const game = Match.create({ boardSize: 6, observationsPerPlayer: 1 });
    play(game, 1, { active: "no_lines" });
    for (let turn = 2; turn < 36; turn++) play(game, turn);
    play(game, 36, { active: "no_lines", auto: "black" });
    expect(game.outcome()).toEqual({ kind: "win", winner: "black", reason: "single_color" });
    expect(game.observationsLeft("black")).toBe(0);
    expect(game.observationsLeft("white")).toBe(0);
});
