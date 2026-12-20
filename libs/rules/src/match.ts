import { observe, type Observation, type ObservationKind } from "./judge";
import type { Rng } from "./rng";
import {
    type Board,
    type Config,
    type Coord,
    DEFAULT_CONFIG,
    type Move,
    type Outcome,
    type Phase,
    type Piece,
    type Placement,
    type Player,
    RulesError,
    type Tier,
    inBounds,
    otherPlayer,
    validateConfig,
} from "./types";

//======================================================================================================================
// Turn history
//======================================================================================================================
export interface TurnResult {
    readonly placement: Placement;
    /** Playback order is active first, then automatic if the full board still needs a decision. */
    readonly observations: readonly Observation[];
}

//======================================================================================================================
// Match state
//======================================================================================================================
interface PlayerState {
    observationsLeft: number;
    highOnCooldown: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
interface MatchSnapshot {
    readonly config: Config;
    readonly currentPlayer: Player;
    readonly lastMove: Placement | null;
    readonly phase: Phase;
    readonly players: Record<Player, PlayerState>;
    readonly board: Board;
}

//----------------------------------------------------------------------------------------------------------------------
/** The board stores probability states throughout play. Each observation owns its collapsed colors. */
export class Match {
    private readonly cells: (Piece | null)[][];
    private readonly players: Record<Player, PlayerState>;
    private _currentPlayer: Player = "black";
    private _lastMove: Placement | null = null;
    private _phase: Phase = { kind: "playing" };
    private _vacancies: number;

    private constructor(readonly config: Config) {
        const { boardSize, observationsPerPlayer } = config;
        this.cells = Array.from({ length: boardSize }, () => new Array<Piece | null>(boardSize).fill(null));
        this._vacancies = boardSize * boardSize;
        this.players = {
            black: { observationsLeft: observationsPerPlayer, highOnCooldown: false },
            white: { observationsLeft: observationsPerPlayer, highOnCooldown: false },
        };
    }

    static create(config: Partial<Config> = {}): Match {
        const settings = { ...DEFAULT_CONFIG, ...config };
        validateConfig(settings);
        return new Match(Object.freeze(settings));
    }

    /** @internal Resume a trusted snapshot without replaying moves or retaining its mutable rows and counters. */
    static restore(snapshot: MatchSnapshot): Match {
        const match = Match.create(snapshot.config);
        match._currentPlayer = snapshot.currentPlayer;
        match._lastMove = snapshot.lastMove;
        match._phase = snapshot.phase;
        match.players.black = { ...snapshot.players.black };
        match.players.white = { ...snapshot.players.white };
        for (let y = 0; y < match.config.boardSize; y++) {
            for (let x = 0; x < match.config.boardSize; x++) {
                const piece = snapshot.board[y][x];
                match.cells[y][x] = piece;
                if (piece !== null) match._vacancies--;
            }
        }
        return match;
    }

    get board(): Board {
        return this.cells;
    }

    /** The next player to act, or the player who made the final move. */
    get currentPlayer(): Player {
        return this._currentPlayer;
    }

    get lastMove(): Placement | null {
        return this._lastMove;
    }

    get phase(): Phase {
        return this._phase;
    }

    get vacancies(): number {
        return this._vacancies;
    }

    pieceAt(coord: Coord): Piece | null {
        return inBounds(coord, this.config.boardSize) ? this.cells[coord.y][coord.x] : null;
    }

    observationsLeft(player: Player): number {
        return this.players[player].observationsLeft;
    }

    isHighTierOnCooldown(player: Player): boolean {
        return this.players[player].highOnCooldown;
    }

    canPlayTier(tier: Tier): boolean {
        return this.phase.kind !== "finished" && (tier === "low" || !this.isHighTierOnCooldown(this.currentPlayer));
    }

    canObserve(): boolean {
        return this.phase.kind === "playing" && this.observationsLeft(this.currentPlayer) > 0;
    }

    canPlaceAt(coord: Coord): boolean {
        return this.phase.kind !== "finished"
            && inBounds(coord, this.config.boardSize)
            && this.cells[coord.y][coord.x] === null;
    }

    outcome(): Outcome | null {
        return this.phase.kind === "finished" ? this.phase.outcome : null;
    }

    play(move: Move, rng: Rng): TurnResult {
        const { coord, tier, observe = false } = move;
        const { x, y } = coord;
        if (this.phase.kind === "finished") throw new RulesError("GameOver");
        if (!inBounds(coord, this.config.boardSize)) throw new RulesError("OutOfBounds");
        if (this.cells[y][x] !== null) throw new RulesError("Occupied");
        if (!this.canPlayTier(tier)) throw new RulesError("HighTierOnCooldown");
        if (observe && !this.canObserve()) throw new RulesError("NoObservations");

        const player = this.currentPlayer;
        const state = this.players[player];
        const placement = { player, move: { coord: { x, y }, tier, observe } };
        const observations: Observation[] = [];
        const turn = { placement, observations };
        this.cells[y][x] = { player, tier };
        this._vacancies--;
        state.highOnCooldown = tier === "high";
        this._lastMove = placement;

        if (observe) {
            state.observationsLeft--;
            if (this.recordObservation("active", observations, rng)) return turn;
        }

        // A full board takes precedence over starting or continuing the extra placements.
        if (this.vacancies === 0 || (this.phase.kind === "endgame" && this.phase.remaining === 1)) {
            this.recordObservation("endgame_auto", observations, rng);
            return turn;
        }

        const next = otherPlayer(player);
        if (this.phase.kind === "endgame") {
            this._phase = { kind: "endgame", remaining: 1 };
        } else if (observe && state.observationsLeft === 0 && this.observationsLeft(next) === 0) {
            const remaining = player === "white" && this.vacancies >= 2 ? 2 : 1;
            this._phase = { kind: "endgame", remaining };
        }
        this._currentPlayer = next;
        return turn;
    }

    private recordObservation(kind: ObservationKind, observations: Observation[], rng: Rng): Outcome | null {
        const snapshot = observe(this.board, this.config, kind, this.currentPlayer, rng);
        observations.push(snapshot);
        if (snapshot.outcome) {
            this._phase = { kind: "finished", outcome: snapshot.outcome };
        }
        return snapshot.outcome;
    }
}
