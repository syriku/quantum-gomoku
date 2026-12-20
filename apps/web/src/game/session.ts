import {
    type Config,
    Match,
    type Move,
    type Observation,
    randomSeed,
    SplitMix64,
    type TurnResult,
} from "@quantum/rules";

//======================================================================================================================
// Local play and observation playback
//======================================================================================================================
export type Mode = "menu" | "local_hotseat";

//----------------------------------------------------------------------------------------------------------------------
export type State = "idle" | "playing" | "revealing" | "finished";

//----------------------------------------------------------------------------------------------------------------------
export const REVEAL_DURATION = 5.0;

//----------------------------------------------------------------------------------------------------------------------
export interface RevealState {
    snapshotIndex: number;
    remaining: number;
    elapsed: number;
}

//----------------------------------------------------------------------------------------------------------------------
export class SessionError extends Error {
    constructor(readonly code: "NotLocal" | "NotPlaying") {
        super(code);
        this.name = "SessionError";
    }
}

//======================================================================================================================
// Game session
//======================================================================================================================
export class Session {
    mode: Mode = "menu";
    state: State = "idle";
    match = Match.create();
    matchId = 0;
    turnSeq = 0;
    lastTurn: TurnResult | null = null;
    reveal: RevealState = { snapshotIndex: 0, remaining: 0, elapsed: 0 };

    private localSeeds = new SplitMix64(0n);
    private turnSeed = 0n;

    startLocal(config?: Partial<Config>, seed?: bigint | number | null): void {
        const match = Match.create(config);
        this.localSeeds = new SplitMix64(BigInt(seed ?? randomSeed()));
        this.turnSeed = this.localSeeds.nextBigInt();
        this.beginMatch(match, 1);
    }

    restartLocal(): void {
        if (this.mode !== "local_hotseat") throw new SessionError("NotLocal");
        this.beginMatch(Match.create(this.match.config), (this.matchId + 1) >>> 0);
    }

    leave(): void {
        Object.assign(this, new Session());
    }

    tick(dt: number): void {
        if (this.state !== "revealing") return;
        const seconds = Number.isFinite(dt) ? Math.max(0, dt) : 0;
        this.reveal.elapsed += seconds;
        this.reveal.remaining = Math.max(0, REVEAL_DURATION - this.reveal.elapsed);
        if (this.reveal.remaining === 0) this.advanceReveal();
    }

    canSubmitMove(): boolean {
        return this.mode === "local_hotseat" && this.state === "playing";
    }

    submitMove(move: Move): TurnResult {
        if (!this.canSubmitMove()) throw new SessionError("NotPlaying");

        // Reserve the next seed only after this placement succeeds, even on turns without an observation.
        const turn = this.match.play(move, new SplitMix64(this.turnSeed));
        this.turnSeed = this.localSeeds.nextBigInt();
        this.turnSeq++;
        this.lastTurn = turn;
        this.showSnapshot(0);
        return turn;
    }

    observation(): Observation | null {
        const snapshots = this.lastTurn?.observations;
        if (!snapshots) return null;
        if (this.state === "revealing") return snapshots[this.reveal.snapshotIndex];
        return this.match.phase.kind === "finished" ? snapshots.at(-1) ?? null : null;
    }

    requestSkipReveal(): void {
        if (this.state === "revealing") this.advanceReveal();
    }

    private beginMatch(match: Match, id: number): void {
        this.mode = "local_hotseat";
        this.match = match;
        this.matchId = id;
        this.turnSeq = 0;
        this.lastTurn = null;
        this.showSnapshot(0);
    }

    private showSnapshot(index: number): void {
        const snapshot = this.lastTurn?.observations[index];
        this.reveal = { snapshotIndex: 0, remaining: 0, elapsed: 0 };
        if (!snapshot) {
            this.state = "playing";
            return;
        }

        this.reveal.snapshotIndex = index;
        if (snapshot.outcome) {
            this.state = "finished";
        } else {
            this.reveal.remaining = REVEAL_DURATION;
            this.state = "revealing";
        }
    }

    private advanceReveal(): void {
        this.showSnapshot(this.reveal.snapshotIndex + 1);
    }
}
