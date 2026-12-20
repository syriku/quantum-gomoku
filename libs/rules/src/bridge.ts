import type { Observation } from "./judge";
import { Match, type TurnResult } from "./match";
import { SplitMix64, type Rng } from "./rng";
import {
    type Config,
    type Move,
    type Outcome,
    type Phase,
    type Piece,
    RulesError,
    type RulesErrorCode as RulesErrorName,
    validateConfig as checkConfig,
} from "./types";

//======================================================================================================================
// QuickJS-NG protocol v1
//======================================================================================================================
// Offsets are zero-based, with no padding. All fields are u8 except the two explicit little-endian u16 counts.
// Player: 0 black, 1 white. Tier: 0 high, 1 low. Boolean: 0 false, 1 true. Coordinates start at the top left.
// Config[4]: boardSize N, observationsPerPlayer, highProb, lowProb. Move[4]: x, y, tier, observe.
// Outcome: 0 none, 1/2 black/white single_color, 3/4 black/white active_priority, 5 draw both_colors, 6 draw no_lines.
//
// MatchState[18 + N*N]:
//    0..3   Config
//    4      currentPlayer
//    5..8   black observationsLeft, black highOnCooldown, white observationsLeft, white highOnCooldown
//    9..10  phase, detail: (0,0) playing, (1,remaining) endgame, (2,Outcome) finished
//   11..12  vacancies (u16 LE)
//   13..17  last placement: Player, Move[4] or FF 00 00 00 00 if absent
//   18..    N*N row-major cells: 0 empty, 1 black high, 2 black low, 3 white high, 4 white low
//
// WinningLine[6]: color (Player), startX, startY, endX, endY, len. Endpoints are inclusive.
// Observation[6 + N*N + 6*L]:
//    0..3   kind (0 active, 1 endgame_auto), triggerPlayer, N, Outcome
//    4..5   line count L (u16 LE)
//    6..    N*N row-major colors (0 empty, 1 black, 2 white), then L WinningLines in discovery order
// TurnResult: placement is the new MatchState's last placement, stored only once. The trailing bytes are
// observationCount (0..2) followed by that many Observations in playback order (active before endgame_auto).
//
// validateConfig returns a numeric status. All other responses begin with status, the only byte on a rules error.
// On success createMatch appends MatchState and both play functions append MatchState then the TurnResult tail.
// Pass only the MatchState slice back to play. Version is out of band. The caller supplies reachable states.
// Wrong frame lengths, unknown tags and inconsistent vacancy counts throw RangeError.
export const BRIDGE_PROTOCOL_VERSION = 1;

//----------------------------------------------------------------------------------------------------------------------
export const RulesErrorCode = {
    Ok: 0,
    InvalidBoardSize: 1,
    InvalidObservationCount: 2,
    InvalidProbabilities: 3,
    GameOver: 4,
    OutOfBounds: 5,
    Occupied: 6,
    HighTierOnCooldown: 7,
    NoObservations: 8,
} as const satisfies Record<RulesErrorName | "Ok", number>;

//----------------------------------------------------------------------------------------------------------------------
function errorCode(error: unknown): number {
    if (error instanceof RulesError) return RulesErrorCode[error.code];
    throw error;
}

//======================================================================================================================
// Wire tags
//======================================================================================================================
const players = ["black", "white"] as const;

//----------------------------------------------------------------------------------------------------------------------
const tiers = ["high", "low"] as const;

//----------------------------------------------------------------------------------------------------------------------
const pieces: readonly (Piece | null)[] = [
    null,
    { player: "black", tier: "high" },
    { player: "black", tier: "low" },
    { player: "white", tier: "high" },
    { player: "white", tier: "low" },
];

//----------------------------------------------------------------------------------------------------------------------
const finishedOutcomes: readonly Outcome[] = [
    { kind: "win", winner: "black", reason: "single_color" },
    { kind: "win", winner: "white", reason: "single_color" },
    { kind: "win", winner: "black", reason: "active_priority" },
    { kind: "win", winner: "white", reason: "active_priority" },
    { kind: "draw", reason: "both_colors" },
    { kind: "draw", reason: "no_lines" },
];

//----------------------------------------------------------------------------------------------------------------------
function readTag<T>(tags: readonly T[], value: number): T {
    if (tags[value] === undefined) throw new RangeError("Invalid rules protocol tag");
    return tags[value];
}

//----------------------------------------------------------------------------------------------------------------------
function outcomeCode(outcome: Outcome | null): number {
    if (outcome === null) return 0;
    if (outcome.kind === "draw") return outcome.reason === "both_colors" ? 5 : 6;
    return (outcome.reason === "single_color" ? 1 : 3) + players.indexOf(outcome.winner);
}

//======================================================================================================================
// Request decoding
//======================================================================================================================
function readConfig(bytes: Uint8Array): Config {
    if (bytes.length !== 4) throw new RangeError("Expected four Config bytes");
    return { boardSize: bytes[0], observationsPerPlayer: bytes[1], highProb: bytes[2], lowProb: bytes[3] };
}

//----------------------------------------------------------------------------------------------------------------------
function readMove(bytes: Uint8Array): Move {
    if (bytes.length !== 4) throw new RangeError("Expected four Move bytes");
    return {
        coord: { x: bytes[0], y: bytes[1] },
        tier: readTag(tiers, bytes[2]),
        observe: readTag([false, true], bytes[3]),
    };
}

//----------------------------------------------------------------------------------------------------------------------
function readPhase(tag: number, detail: number): Phase {
    if (tag === 0 && detail === 0) return { kind: "playing" };
    if (tag === 1 && (detail === 1 || detail === 2)) return { kind: "endgame", remaining: detail };
    if (tag === 2) return { kind: "finished", outcome: readTag(finishedOutcomes, detail - 1) };
    throw new RangeError("Invalid match phase");
}

//----------------------------------------------------------------------------------------------------------------------
function readMatch(bytes: Uint8Array): Match {
    const config = readConfig(bytes.subarray(0, 4));
    checkConfig(config);
    const size = config.boardSize;
    if (bytes.length !== 18 + size * size) throw new RangeError("Invalid MatchState length");

    const match = Match.restore({
        config,
        currentPlayer: readTag(players, bytes[4]),
        players: {
            black: { observationsLeft: bytes[5], highOnCooldown: readTag([false, true], bytes[6]) },
            white: { observationsLeft: bytes[7], highOnCooldown: readTag([false, true], bytes[8]) },
        },
        phase: readPhase(bytes[9], bytes[10]),
        lastMove: bytes[13] === 0xff ? null : {
            player: readTag(players, bytes[13]),
            move: readMove(bytes.subarray(14, 18)),
        },
        board: Array.from({ length: size }, (_, y) =>
            Array.from({ length: size }, (_, x) => readTag(pieces, bytes[18 + y * size + x])),
        ),
    });
    if (match.vacancies !== (bytes[11] | (bytes[12] << 8))) throw new RangeError("Inconsistent vacancy count");
    return match;
}

//======================================================================================================================
// Response encoding
//======================================================================================================================
function writeObservation(bytes: number[], snapshot: Observation): void {
    const { kind, triggerPlayer, boardSize, outcome, colors, lines } = snapshot;
    bytes.push(kind === "active" ? 0 : 1, players.indexOf(triggerPlayer), boardSize, outcomeCode(outcome));
    bytes.push(lines.length & 0xff, lines.length >>> 8);
    for (const row of colors) {
        for (const color of row) bytes.push(color === null ? 0 : 1 + players.indexOf(color));
    }
    for (const { color, start, end, len } of lines) {
        bytes.push(players.indexOf(color), start.x, start.y, end.x, end.y, len);
    }
}

//----------------------------------------------------------------------------------------------------------------------
function response(match: Match, turn?: TurnResult): Uint8Array {
    const { boardSize, observationsPerPlayer, highProb, lowProb } = match.config;
    const { currentPlayer, phase, vacancies, lastMove } = match;
    const bytes: number[] = [RulesErrorCode.Ok, boardSize, observationsPerPlayer, highProb, lowProb];
    bytes.push(players.indexOf(currentPlayer));
    for (const player of players) {
        bytes.push(match.observationsLeft(player), Number(match.isHighTierOnCooldown(player)));
    }
    switch (phase.kind) {
        case "playing": bytes.push(0, 0); break;
        case "endgame": bytes.push(1, phase.remaining); break;
        case "finished": bytes.push(2, outcomeCode(phase.outcome)); break;
    }
    bytes.push(vacancies & 0xff, vacancies >>> 8);
    if (lastMove === null) {
        bytes.push(0xff, 0, 0, 0, 0);
    } else {
        const { player, move: { coord, tier, observe } } = lastMove;
        bytes.push(players.indexOf(player), coord.x, coord.y, tiers.indexOf(tier), observe ? 1 : 0);
    }
    for (const row of match.board) {
        for (const piece of row) {
            bytes.push(piece === null ? 0 : 1 + 2 * players.indexOf(piece.player) + tiers.indexOf(piece.tier));
        }
    }
    if (turn) {
        bytes.push(turn.observations.length);
        for (const snapshot of turn.observations) writeObservation(bytes, snapshot);
    }
    return Uint8Array.from(bytes);
}

//======================================================================================================================
// Stateless QuickJS entry points
//======================================================================================================================
function validateConfig(configBytes: Uint8Array): number {
    try {
        checkConfig(readConfig(configBytes));
        return RulesErrorCode.Ok;
    } catch (error) {
        return errorCode(error);
    }
}

//----------------------------------------------------------------------------------------------------------------------
function createMatch(configBytes: Uint8Array): Uint8Array {
    try {
        return response(Match.create(readConfig(configBytes)));
    } catch (error) {
        return Uint8Array.of(errorCode(error));
    }
}

//----------------------------------------------------------------------------------------------------------------------
function play(stateBytes: Uint8Array, moveBytes: Uint8Array, rng: Rng): Uint8Array {
    try {
        const match = readMatch(stateBytes);
        const turn = match.play(readMove(moveBytes), rng);
        return response(match, turn);
    } catch (error) {
        return Uint8Array.of(errorCode(error));
    }
}

//----------------------------------------------------------------------------------------------------------------------
function playTurn(stateBytes: Uint8Array, moveBytes: Uint8Array, seedLo: number, seedHi: number): Uint8Array {
    const seed = (BigInt(seedHi >>> 0) << 32n) | BigInt(seedLo >>> 0);
    return play(stateBytes, moveBytes, new SplitMix64(seed));
}

//----------------------------------------------------------------------------------------------------------------------
/** Cycle through 0..99 draws across both snapshots, restarting at index zero on each call. */
function playTurnWithDraws(stateBytes: Uint8Array, moveBytes: Uint8Array, draws: Uint8Array): Uint8Array {
    let index = 0;
    return play(stateBytes, moveBytes, {
        nextUintLessThan(bound) {
            const draw = draws[index++ % draws.length];
            if (draw === undefined || draw >= bound) throw new RangeError("Expected a draw in 0..99");
            return draw;
        },
    });
}

//----------------------------------------------------------------------------------------------------------------------
const bridge = Object.freeze({
    version: BRIDGE_PROTOCOL_VERSION,
    validateConfig,
    createMatch,
    playTurn,
    playTurnWithDraws,
});

//----------------------------------------------------------------------------------------------------------------------
declare global {
    var __quantumRules: typeof bridge;
}

//----------------------------------------------------------------------------------------------------------------------
globalThis.__quantumRules = bridge;
