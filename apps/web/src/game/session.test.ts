import { throws } from "node:assert/strict";
import { expect, test } from "vitest";
import { Match, type Move, RulesError, type Tier } from "@quantum/rules";
import { Session, SessionError } from "./session";

//======================================================================================================================
// Hotseat play and observation playback
//======================================================================================================================
function move(x: number, y: number, tier: Tier = "low", observe = false): Move {
    return { coord: { x, y }, tier, observe };
}

//----------------------------------------------------------------------------------------------------------------------
test("leaving an active reveal restores the idle menu and rejects local actions", () => {
    const game = new Session();
    game.startLocal();
    game.submitMove(move(0, 0, "low", true));
    game.leave();
    game.tick(10);
    game.requestSkipReveal();
    expect(game.mode).toBe("menu");
    expect(game.state).toBe("idle");
    expect(game.matchId).toBe(0);
    expect(game.turnSeq).toBe(0);
    expect(game.match).toEqual(Match.create());
    expect(game.lastTurn).toBeNull();
    expect(game.observation()).toBeNull();
    expect(game.canSubmitMove()).toBe(false);
    throws(() => game.restartLocal(), error => error instanceof SessionError && error.code === "NotLocal");
    throws(() => game.submitMove(move(0, 0)), error => error instanceof SessionError && error.code === "NotPlaying");
});

//----------------------------------------------------------------------------------------------------------------------
test("reveals last five seconds or until skipped, and each player has a separate 90% cooldown", () => {
    const game = new Session();
    game.startLocal({}, 42);
    expect(game.mode).toBe("local_hotseat");
    expect(game.canSubmitMove()).toBe(true);

    const first = game.submitMove(move(0, 0, "high", true));
    expect(game.lastTurn).toBe(first);
    expect(game.state).toBe("revealing");
    expect(game.reveal).toEqual({ snapshotIndex: 0, remaining: 5, elapsed: 0 });
    expect(game.observation()).toBe(first.observations[0]);
    expect(game.observation()).toMatchObject({ kind: "active", outcome: null });
    expect(game.canSubmitMove()).toBe(false);
    const white = move(1, 0, "high", true);
    throws(() => game.submitMove(white), { code: "NotPlaying" });

    game.tick(4.75);
    for (const dt of [-1, NaN, Infinity, -Infinity]) {
        game.tick(dt);
        expect(game.reveal).toEqual({ snapshotIndex: 0, remaining: 0.25, elapsed: 4.75 });
        expect(game.state).toBe("revealing");
    }
    game.tick(0.25);
    expect(game.state).toBe("playing");
    expect(game.observation()).toBeNull();
    expect(game.match.currentPlayer).toBe("white");
    expect(game.match.pieceAt({ x: 0, y: 0 })?.tier).toBe("high");

    game.submitMove(white);
    game.requestSkipReveal();
    expect(game.state).toBe("playing");
    expect(game.observation()).toBeNull();
    expect(game.match.currentPlayer).toBe("black");
    throws(() => game.submitMove(move(2, 0, "high")), { code: "HighTierOnCooldown" });
    game.submitMove(move(2, 0));
    throws(() => game.submitMove(move(3, 0, "high")), { code: "HighTierOnCooldown" });
    game.submitMove(move(3, 0));
    game.submitMove(move(4, 0, "high"));
    expect(game.turnSeq).toBe(5);
});

//----------------------------------------------------------------------------------------------------------------------
test("only accepted placements consume a turn seed, and restarting continues the stream", () => {
    const game = new Session();
    game.startLocal({}, 9n);
    const first = game.submitMove(move(0, 0));
    throws(() => game.submitMove(move(0, 0, "low", true)), { code: "Occupied" });
    expect(game.turnSeq).toBe(1);
    expect(game.lastTurn).toBe(first);
    expect(game.observation()).toBeNull();

    // The second seed rolls 30 and 85. The third rolls 72 and 78, so consuming a seed on rejection changes the board.
    const second = game.submitMove(move(1, 0, "low", true));
    expect(second.observations[0].colors[0].slice(0, 2)).toEqual(["black", "black"]);
    game.restartLocal();
    expect(game.reveal).toEqual({ snapshotIndex: 0, remaining: 0, elapsed: 0 });
    game.submitMove(move(0, 0, "low", true));
    expect(game.observation()?.colors[0][0]).toBe("white");
});

//----------------------------------------------------------------------------------------------------------------------
test("starting with invalid settings leaves the current game intact", () => {
    const game = new Session();
    game.startLocal({}, 0);
    const turn = game.submitMove(move(0, 0, "low", true));
    game.tick(1);
    expect(() => game.startLocal({ boardSize: 4 }, null)).toThrow(RulesError);
    expect(game.state).toBe("revealing");
    expect(game.observation()).toBe(turn.observations[0]);
    expect(game.reveal.remaining).toBe(4);
});

//======================================================================================================================
// Endgame and final observations
//======================================================================================================================
test("exhausting both budgets allows two extra placements and holds the automatic draw until restart", () => {
    const game = new Session();
    const config = { observationsPerPlayer: 1 };
    game.startLocal(config, 23);
    expect(game.matchId).toBe(1);
    for (let x = 0; x < 2; x++) {
        game.submitMove(move(x, 0, "low", true));
        game.requestSkipReveal();
    }
    expect(game.match.phase).toEqual({ kind: "endgame", remaining: 2 });
    throws(() => game.submitMove(move(2, 0, "low", true)), { code: "NoObservations" });
    game.submitMove(move(2, 0));
    expect(game.match.phase).toEqual({ kind: "endgame", remaining: 1 });
    game.submitMove(move(3, 0));
    expect(game.state).toBe("finished");
    throws(() => game.submitMove(move(4, 0)), { code: "NotPlaying" });
    game.tick(60);
    game.requestSkipReveal();
    expect(game.observation()).toMatchObject({
        kind: "endgame_auto",
        outcome: { kind: "draw", reason: "no_lines" },
    });

    game.restartLocal();
    expect(game.state).toBe("playing");
    expect(game.matchId).toBe(2);
    expect(game.turnSeq).toBe(0);
    expect(game.match).toEqual(Match.create(config));
    expect(game.observation()).toBeNull();
    expect(game.lastTurn).toBeNull();
});

//----------------------------------------------------------------------------------------------------------------------
test("an active win goes directly to the final snapshot", () => {
    const game = new Session();
    game.startLocal({ lowProb: 0 }, 0);
    for (let x = 0; x < 5; x++) {
        game.submitMove(move(x, 0));
        game.submitMove(move(x, 1, "low", x === 4));
    }
    expect(game.state).toBe("finished");
    expect(game.canSubmitMove()).toBe(false);
    expect(game.observation()).toMatchObject({
        kind: "active",
        outcome: { kind: "win", winner: "white", reason: "active_priority" },
    });
});

//----------------------------------------------------------------------------------------------------------------------
test.each([
    // SplitMix64 rolls 22 then 95 for seed 3, matching the color order of the Zig fixture.
    { action: "skip", seed: 3, active: "black", final: "white" },
    { action: "timeout", seed: 1, active: "white", final: "black" },
])("turn 169 shows the active snapshot before the automatic draw on $action", ({ action, seed, active, final }) => {
    const game = new Session();
    // Invert the low stones in paired columns to prevent lines in all four directions.
    game.startLocal({ lowProb: 0 }, seed);
    const columns = [0, 2, 1, 3, 4, 6, 5, 7, 8, 10, 9, 11, 12];
    for (let y = 0; y < 13; y++) {
        for (const x of columns) {
            const last = x === 12 && y === 12;
            game.submitMove(move(x, y, last ? "high" : "low", last));
        }
    }
    expect(game.turnSeq).toBe(169);
    expect(game.lastTurn?.observations).toHaveLength(2);
    expect(game.match.phase.kind).toBe("finished");
    expect(game.state).toBe("revealing");
    expect(game.reveal.snapshotIndex).toBe(0);
    expect(game.observation()).toBe(game.lastTurn?.observations[0]);
    expect(game.observation()).toMatchObject({ kind: "active", outcome: null });
    expect(game.observation()?.colors[12][12]).toBe(active);

    if (action === "skip") game.requestSkipReveal();
    else game.tick(6);
    expect(game.state).toBe("finished");
    expect(game.reveal).toEqual({ snapshotIndex: 1, remaining: 0, elapsed: 0 });
    expect(game.observation()).toBe(game.lastTurn?.observations[1]);
    expect(game.observation()).toMatchObject({
        kind: "endgame_auto",
        outcome: { kind: "draw", reason: "no_lines" },
    });
    expect(game.observation()?.colors[12][12]).toBe(final);
});
