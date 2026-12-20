import {
    AMBER,
    BORDER,
    type CameraSize,
    CORAL,
    CYAN,
    DEFAULT_CAMERA,
    DISABLED,
    ELEVATED,
    GOLD,
    type InputFrame,
    MUTED,
    PRESSED,
    PRIMARY,
    SECONDARY,
    WHITE,
    withAlpha,
} from "../engine";
import { type Coord, DEFAULT_CONFIG, type Match, type Outcome, type Player, type Tier } from "@quantum/rules";
import { computeTabletopLayout, DESKTOP_BOARD_GEOMETRY, type TabletopLayout } from "./boardLayout";
import { type BoardRenderOptions, probabilityTexture } from "./boardView";
import type { PlayMode } from "./playMode";
import { REVEAL_DURATION, type Session } from "./session";
import type { UiWidgets } from "./uiWidgets";

//======================================================================================================================
// Screen transitions and board interaction
//======================================================================================================================
const HUD_X = 580;

//----------------------------------------------------------------------------------------------------------------------
export class UiView {
    tier: Tier = "high";
    observeArmed = false;
    stagedCoord: Coord | null = null;
    restartConfirmRemaining = 0;
    private match: Match | null = null;
    private turnSeq = 0;

    constructor(public playMode: PlayMode = "desktop") {}

    frame(
        widgets: UiWidgets,
        session: Session,
        drawBackground?: (options?: BoardRenderOptions) => void,
        dt = 0,
        camera: CameraSize = DEFAULT_CAMERA,
    ): void {
        this.syncTurn(session);
        const layout = this.playMode === "tabletop" ? computeTabletopLayout(camera) : null;
        this.restartConfirmRemaining = Math.max(0, this.restartConfirmRemaining - dt);
        if (widgets.input.escape && session.state !== "idle") {
            if (layout && this.stagedCoord) this.stagedCoord = null;
            else if (this.observeArmed) this.observeArmed = false;
            else this.back(session);
        }

        this.boardInput(widgets.input, session, layout);
        // Commit board input before painting the board, then put the controls above it.
        if (layout) {
            drawBackground?.({
                geometry: layout.board,
                camera,
                symmetricStones: true,
                stagedCoord: this.stagedCoord,
            });
        } else {
            drawBackground?.();
        }
        if (session.state === "idle") this.menu(widgets, session);
        else if (layout) this.tabletopHud(widgets, session, layout);
        else this.hud(widgets, session);
    }

    private back(session: Session): void {
        session.leave();
        this.syncTurn(session);
    }

    private restart(session: Session): void {
        session.restartLocal();
        this.syncTurn(session);
    }

    private syncTurn(session: Session): void {
        const newMatch = this.match !== session.match;
        if (newMatch) this.tier = "high";
        const newTurn = newMatch || this.turnSeq !== session.turnSeq;
        if (newTurn) {
            this.stagedCoord = null;
            this.restartConfirmRemaining = 0;
        }
        if (newTurn || !session.canSubmitMove() || !session.match.canObserve()) {
            this.observeArmed = false;
        }
        if (session.match.isHighTierOnCooldown(session.match.currentPlayer)) this.tier = "low";
        this.match = session.match;
        this.turnSeq = session.turnSeq;
    }

    private boardInput(input: InputFrame, session: Session, layout: TabletopLayout | null): void {
        const board = layout?.board ?? DESKTOP_BOARD_GEOMETRY;
        const click = input.clicked ? input.mouse : null;
        if (session.state === "revealing") {
            if (input.skip || (click && board.contains(click))) session.requestSkipReveal();
            return;
        }
        if (!session.canSubmitMove()) return;

        const { match } = session;
        if (input.high && match.canPlayTier("high")) this.tier = "high";
        if (input.low) this.tier = "low";
        if (input.toggle && match.canObserve()) this.observeArmed = !this.observeArmed;
        if (!click || !board.contains(click)) return;
        const coord = board.pick(click);
        if (!coord || !match.canPlaceAt(coord)) {
            this.stagedCoord = null;
            return;
        }
        const staged = this.stagedCoord;
        if (layout && (!staged || staged.x !== coord.x || staged.y !== coord.y)) {
            this.stagedCoord = coord;
            return;
        }
        session.submitMove({ coord, tier: this.tier, observe: this.observeArmed });
        this.syncTurn(session);
    }

    private menu(w: UiWidgets, session: Session): void {
        w.panel("modal", 0, 0);
        w.rect(-202, -201, 100, 2, BORDER);
        w.rect(202, -201, 100, 2, BORDER);
        w.sprite("stone_prob_black_70", -108, -201, 68, 68);
        w.sprite("stone_prob_white_90", -36, -201, 68, 68);
        w.sprite("stone_prob_black_90", 36, -201, 68, 68);
        w.sprite("stone_prob_white_70", 108, -201, 68, 68);
        w.label("QUANTUM", -126, -135, 60, CYAN);
        w.label("GOMOKU", 144, -135, 60, PRIMARY);
        w.label("PLACE A STONE. OBSERVE THE BOARD.", 0, -91, 23, SECONDARY);
        if (w.button("primary", 0, -27, "LOCAL MATCH", true, CYAN)) {
            session.startLocal(DEFAULT_CONFIG, null);
            this.syncTurn(session);
        }

        w.rect(0, 35, 504, 2, BORDER);
        w.label("LOCAL 2P HOTSEAT", 0, 69, 28, GOLD);
        for (const mode of ["desktop", "tabletop"] as const) {
            const x = mode === "desktop" ? -211 : 211;
            const accent = this.playMode === mode ? CYAN : null;
            if (w.button("small", x, 69, mode.toUpperCase(), true, accent)) this.playMode = mode;
        }
        if (this.playMode === "tabletop") {
            w.label("TAP TO AIM - TAP AGAIN TO PLACE", 0, 159, 26, PRIMARY);
            return;
        }
        w.label("[1] 90%     [2] 70%", 0, 110, 24, PRIMARY);
        w.label("[O] / [TAB] TOGGLE OBSERVATION", 0, 143, 23, SECONDARY);
        w.label("[SPACE] SKIP REVEAL", 0, 176, 23, SECONDARY);
        w.label("[ESC] DISARM OR RETURN TO MENU", 0, 209, 23, SECONDARY);
    }

    private hud(w: UiWidgets, session: Session): void {
        w.panel("main", HUD_X, 0);
        matchHeader(w, session);
        playerCard(w, session, "black", -241);
        playerCard(w, session, "white", -101);
        w.rect(HUD_X, 353, 460, 2, BORDER);
        if (session.state === "finished") {
            this.results(w, session);
            return;
        }

        this.actions(w, session);
        if (session.state === "revealing") revealBanner(w, session);
        if (w.button("secondary", 460, 409, "RESTART", true)) this.restart(session);
        if (w.button("secondary", 700, 409, "MENU", true)) this.back(session);
    }

    private actions(w: UiWidgets, session: Session): void {
        const { match } = session;
        const active = session.canSubmitMove();
        if (session.state === "revealing") {
            w.label("OBSERVATION IN PROGRESS", HUD_X, -6, 24, CYAN);
        } else {
            w.label("SELECT STONE", HUD_X, -6, 24, SECONDARY);
        }

        for (const tier of ["high", "low"] as const) {
            const high = tier === "high";
            const locked = high && match.isHighTierOnCooldown(match.currentPlayer);
            const enabled = active && !locked;
            const selected = this.tier === tier && enabled;
            const x = high ? 460 : 700;
            if (w.button("tier", x, 87, "", enabled, selected ? CYAN : null)) this.tier = tier;
            const stone = probabilityTexture(match.currentPlayer, tier);
            w.sprite(stone, x - 48, 87, 108, 108, enabled ? WHITE : withAlpha(WHITE, 0.55));
            const tint = !enabled ? MUTED : selected ? CYAN : PRIMARY;
            w.label(high ? "90%" : "70%", x + 48, locked ? 56 : 66, 40, tint);
            w.label(high ? "[1]" : "[2]", x + 48, locked ? 90 : 107, 25, tint);
            if (locked) w.label("LOCKED", x + 48, 121, 22, CORAL);
        }

        const canArm = active && match.canObserve();
        const accent = this.observeArmed ? AMBER : null;
        if (w.button("primary", HUD_X, 214, "OBSERVE AFTER PLACE", canArm, accent)) {
            this.observeArmed = !this.observeArmed;
        }
        if (this.observeArmed) {
            w.label("ARMED: PLACE + OBSERVE", HUD_X, 277, 28, AMBER);
        } else {
            w.label("PLACE ONLY", HUD_X, 277, 28, active ? PRIMARY : MUTED);
        }
        w.label(phaseHint(match), HUD_X, 314, 23, canArm ? SECONDARY : MUTED);
    }

    private results(w: UiWidgets, session: Session): void {
        const outcome = session.observation()?.outcome;
        if (!outcome) throw new Error("Missing outcome for the final board");
        let headline: string;
        let reason: string;
        if (outcome.kind === "win") {
            headline = outcome.winner === "black" ? "BLACK WINS!" : "WHITE WINS!";
            reason = outcome.reason === "single_color" ? "5+ IN A ROW" : "BOTH CONNECTED - OBSERVER WINS";
        } else {
            headline = "DRAW";
            reason = outcome.reason === "both_colors" ? "ENDGAME - BOTH CONNECTED" : "ENDGAME - NO 5-IN-A-ROW";
        }
        w.label(headline, HUD_X, 37, 54, GOLD);
        w.label(reason, HUD_X, 93, 24, SECONDARY);
        if (w.button("primary", HUD_X, 215, "PLAY AGAIN", true, CYAN)) this.restart(session);
        if (w.button("secondary", HUD_X, 409, "MAIN MENU", true)) this.back(session);
    }

    private tabletopHud(w: UiWidgets, session: Session, layout: TabletopLayout): void {
        const outcome = session.observation()?.outcome;
        const confirmRestart = this.restartConfirmRemaining > 0;
        let menu = false;
        let restart = false;
        for (const player of ["black", "white"] as const) {
            const dock = player === "black" ? layout.blackDock : layout.whiteDock;
            w.withTransform(dock.x, dock.y, dock.rotation, () => {
                if (outcome) {
                    if (resultDock(w, player, outcome)) restart = true;
                } else {
                    this.playDock(w, session, player, layout);
                }

                if (w.circleButton(-455, 0, 68, true, null)) menu = true;
                w.sprite("ui_icon_menu", -455, 0, 34, 34, SECONDARY);
                if (w.circleButton(455, 0, 68, true, confirmRestart ? CORAL : null)) restart = true;
                w.sprite("ui_icon_restart", 455, 0, 34, 34, confirmRestart ? CORAL : SECONDARY);
            });
        }

        // Both players see the same match and confirmation state throughout the frame.
        if (menu) this.back(session);
        else if (restart) {
            if (outcome || confirmRestart) this.restart(session);
            else this.restartConfirmRemaining = 2.5;
        }
    }

    private playDock(w: UiWidgets, session: Session, player: Player, layout: TabletopLayout): void {
        const { match } = session;
        const active = match.currentPlayer === player;
        const enabled = active && session.canSubmitMove();
        const alpha = active ? 1 : 0.38;
        const tint = withAlpha(WHITE, alpha);
        const armed = active && this.observeArmed;
        const accent = armed ? AMBER : CYAN;
        w.dockBar(0, 0, 740, 126, active ? ELEVATED : DISABLED, active ? accent : null);
        w.sprite(`stone_solid_${player}`, -295, 0, 76, 76, tint);

        const highLocked = match.isHighTierOnCooldown(player);
        const highEnabled = enabled && !highLocked;
        const highSelected = highEnabled && this.tier === "high";
        const lowSelected = enabled && this.tier === "low";
        if (w.circleButton(-155, 0, 98, highEnabled, highSelected ? CYAN : null)) this.tier = "high";
        w.sprite(probabilityTexture(player, "high", true), -155, 0, 82, 82, tint);
        if (highLocked) w.sprite("ui_icon_lock", -155, 0, 36, 36, withAlpha(CORAL, alpha));
        if (w.circleButton(-35, 0, 98, enabled, lowSelected ? CYAN : null)) this.tier = "low";
        w.sprite(probabilityTexture(player, "low", true), -35, 0, 82, 82, tint);

        const canArm = enabled && match.canObserve();
        if (w.obsButton(195, 0, 240, 92, canArm, armed ? AMBER : null)) {
            this.observeArmed = !this.observeArmed;
        }
        const eye = armed ? AMBER : canArm ? PRIMARY : MUTED;
        w.sprite("ui_icon_eye", 118, 0, 44, 44, withAlpha(eye, alpha));
        const count = match.observationsLeft(player);
        for (let i = 0; i < 3; i++) {
            w.sprite(i < count ? "ui_orb_ready" : "ui_orb_spent", 182 + 42 * i, 0, 34, 34, tint);
        }
        if (match.phase.kind === "endgame") {
            w.pill(46, 0, 54, GOLD);
            w.label(String(match.phase.remaining), 46, 0, 28, GOLD);
        }

        const barY = -(layout.dockOffset - layout.revealBarOffset);
        const trackW = layout.board.size * 0.78;
        if (session.state === "revealing") {
            const progress = Math.max(0, Math.min(1, session.reveal.remaining / REVEAL_DURATION));
            w.rect(0, barY, trackW, 10, PRESSED);
            w.rect(0, barY, trackW * progress, 10, CYAN);
        } else if (enabled && armed) {
            w.rect(0, barY, trackW * 0.55, 6, AMBER);
        }
    }
}

//======================================================================================================================
// Tabletop results
//======================================================================================================================
function resultDock(w: UiWidgets, player: Player, outcome: Outcome): boolean {
    const draw = outcome.kind === "draw";
    const won = !draw && outcome.winner === player;
    const accent = draw ? CYAN : won ? GOLD : null;
    w.dockBar(0, 0, 740, 126, accent ? ELEVATED : DISABLED, accent);
    w.sprite(`stone_solid_${player}`, -295, 0, 76, 76);
    w.label(draw ? "DRAW" : won ? "WIN" : "LOSE", -30, 0, 48, accent ? GOLD : MUTED);
    const restart = w.circleButton(215, 0, 84, true, CYAN);
    w.sprite("ui_icon_restart", 215, 0, 44, 44, PRIMARY);
    return restart;
}

//======================================================================================================================
// Match indicators
//======================================================================================================================
function matchHeader(w: UiWidgets, session: Session): void {
    w.panel("badge", 424, -420, CYAN);
    w.label("LOCAL 2P", 424, -420, 22, CYAN);
    w.label(`MOVES  ${session.turnSeq}`, 716, -420, 24, SECONDARY);
    const { phase, currentPlayer } = session.match;
    const finished = session.state === "finished";
    const title = finished ? "FINAL BOARD" : currentPlayer === "black" ? "BLACK TURN" : "WHITE TURN";
    w.label(title, HUD_X, phase.kind === "endgame" ? -370 : -355, 44, finished ? GOLD : CYAN);
    if (phase.kind === "endgame") {
        const text = phase.remaining === 1 ? "ENDGAME   1 MOVE LEFT" : "ENDGAME   2 MOVES LEFT";
        // The atlas has no bullet. Center a gold dot in the three-space gap.
        const dotX = HUD_X + (8.5 - text.length / 2) * 15;
        w.pill(HUD_X, -329, 382, GOLD);
        w.rect(dotX, -329, 5, 5, GOLD);
        w.label(text, HUD_X, -329, 25, GOLD);
    }
}

//----------------------------------------------------------------------------------------------------------------------
function playerCard(w: UiWidgets, session: Session, player: Player, y: number): void {
    const { match } = session;
    const active = match.currentPlayer === player && session.state !== "finished";
    w.panel("card", HUD_X, y, active ? CYAN : null);
    w.sprite(`stone_solid_${player}`, 406, y, 94, 94);
    w.label(player.toUpperCase(), 507, y - 25, 32, player === "black" ? PRIMARY : AMBER);

    const locked = match.isHighTierOnCooldown(player);
    const color = locked ? CORAL : CYAN;
    w.panel("badge", 716, y - 25, color);
    w.label(locked ? "90% LOCKED" : "90% READY", 716, y - 25, 21, color);
    const count = match.observationsLeft(player);
    for (let i = 0; i < 3; i++) {
        w.sprite(i < count ? "ui_orb_ready" : "ui_orb_spent", 476 + 36 * i, y + 24, 32, 32);
    }
    w.label(`OBS: ${count}/3`, 716, y + 24, 24, count > 0 ? SECONDARY : MUTED);
}

//----------------------------------------------------------------------------------------------------------------------
function phaseHint(match: Match): string {
    const { phase } = match;
    switch (phase.kind) {
        case "playing":
            return match.canObserve() ? "[O] / [TAB] TO TOGGLE" : "NO OBSERVATIONS LEFT";
        case "endgame":
            return phase.remaining === 1 ? "AUTO OBSERVE AFTER THIS MOVE" : "AUTO OBSERVE IN 2 MOVES";
        case "finished":
            // A full board may have an active reveal before its automatic final observation.
            return "FINAL OBSERVATION NEXT";
    }
}

//----------------------------------------------------------------------------------------------------------------------
function revealBanner(w: UiWidgets, session: Session): void {
    w.panel("banner", -290, -492);
    w.label("OBSERVATION - NO 5-IN-A-ROW", -408, -505, 25, CYAN);
    w.label(`RESUMING IN ${session.reveal.remaining.toFixed(1)}s`, -408, -479, 24, PRIMARY);
    if (w.button("secondary", 14, -492, "SKIP [SPACE]", true, CYAN)) session.requestSkipReveal();
}
