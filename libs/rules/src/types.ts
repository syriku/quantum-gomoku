//======================================================================================================================
// Rules errors
//======================================================================================================================
export type RulesErrorCode =
    | "InvalidBoardSize"
    | "InvalidObservationCount"
    | "InvalidProbabilities"
    | "GameOver"
    | "OutOfBounds"
    | "Occupied"
    | "HighTierOnCooldown"
    | "NoObservations";

//----------------------------------------------------------------------------------------------------------------------
export class RulesError extends Error {
    constructor(readonly code: RulesErrorCode) {
        super(code);
        this.name = "RulesError";
    }
}

//======================================================================================================================
// Game configuration
//======================================================================================================================
export const MAX_BOARD_SIZE = 19;

//----------------------------------------------------------------------------------------------------------------------
export const WIN_LENGTH = 5;

//----------------------------------------------------------------------------------------------------------------------
export interface Config {
    readonly boardSize: number;
    readonly observationsPerPlayer: number;
    readonly highProb: number;
    readonly lowProb: number;
}

//----------------------------------------------------------------------------------------------------------------------
export const DEFAULT_CONFIG: Config = Object.freeze({
    boardSize: 13,
    observationsPerPlayer: 3,
    highProb: 90,
    lowProb: 70,
});

//----------------------------------------------------------------------------------------------------------------------
export function validateConfig(config: Config): void {
    const { boardSize, observationsPerPlayer, highProb, lowProb } = config;
    if (!Number.isInteger(boardSize) || boardSize < WIN_LENGTH || boardSize > MAX_BOARD_SIZE) {
        throw new RulesError("InvalidBoardSize");
    }
    if (!Number.isInteger(observationsPerPlayer) || observationsPerPlayer < 1 || observationsPerPlayer > 255) {
        throw new RulesError("InvalidObservationCount");
    }
    const wholePercentages = Number.isInteger(lowProb) && Number.isInteger(highProb);
    if (!wholePercentages || lowProb < 0 || lowProb >= highProb || highProb > 100) {
        throw new RulesError("InvalidProbabilities");
    }
}

//----------------------------------------------------------------------------------------------------------------------
/** Whole percentage chance that a stone retains its owner's color. */
export function probabilityForTier(config: Config, tier: Tier): number {
    return tier === "high" ? config.highProb : config.lowProb;
}

//======================================================================================================================
// Board and moves
//======================================================================================================================
export type Player = "black" | "white";

//----------------------------------------------------------------------------------------------------------------------
export function otherPlayer(player: Player): Player {
    return player === "black" ? "white" : "black";
}

//----------------------------------------------------------------------------------------------------------------------
export type Tier = "high" | "low";

//----------------------------------------------------------------------------------------------------------------------
export interface Piece {
    readonly player: Player;
    readonly tier: Tier;
}

//----------------------------------------------------------------------------------------------------------------------
/** Zero-based intersections with x increasing rightwards and y downwards. */
export interface Coord {
    readonly x: number;
    readonly y: number;
}

//----------------------------------------------------------------------------------------------------------------------
export function inBounds({ x, y }: Coord, size: number): boolean {
    return Number.isInteger(x) && Number.isInteger(y) && x >= 0 && y >= 0 && x < size && y < size;
}

//----------------------------------------------------------------------------------------------------------------------
export type Board = ReadonlyArray<ReadonlyArray<Piece | null>>;

//----------------------------------------------------------------------------------------------------------------------
export interface Move {
    readonly coord: Coord;
    readonly tier: Tier;
    readonly observe?: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
export interface Placement {
    readonly player: Player;
    readonly move: Move;
}

//======================================================================================================================
// Adjudication
//======================================================================================================================
export type Outcome =
    | { readonly kind: "win"; readonly winner: Player; readonly reason: "single_color" | "active_priority" }
    | { readonly kind: "draw"; readonly reason: "both_colors" | "no_lines" };

//----------------------------------------------------------------------------------------------------------------------
export type Phase =
    | { readonly kind: "playing" }
    | { readonly kind: "endgame"; readonly remaining: 1 | 2 }
    | { readonly kind: "finished"; readonly outcome: Outcome };
