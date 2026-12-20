import {
    AMBER,
    type CameraSize,
    CYAN,
    DEFAULT_CAMERA,
    type RenderSurface,
    rgba8,
    type WasmGraphics,
    WHITE,
    withAlpha,
} from "../engine";
import { type Coord, coordAt, type Observation, type Player, type Tier, type WinningLine } from "@quantum/rules";
import { BOARD_SIZE, type BoardGeometry, DESKTOP_BOARD_GEOMETRY, GRID_SIZE, type Vec2 } from "./boardLayout";
import type { Session } from "./session";

//======================================================================================================================
// Stone graphics and cursor preview
//======================================================================================================================
export interface BoardRenderOptions {
    readonly geometry?: BoardGeometry;
    readonly camera?: CameraSize;
    readonly symmetricStones?: boolean;
    /** Undefined follows the mouse. Null leaves the tabletop preview empty. */
    readonly stagedCoord?: Coord | null;
}

//----------------------------------------------------------------------------------------------------------------------
const ARMED_TINT = rgba8(255, 83, 54, 255);

//----------------------------------------------------------------------------------------------------------------------
export function probabilityTexture(player: Player, tier: Tier, symmetric = false): string {
    return `stone_${symmetric ? "sym" : "prob"}_${player}_${tier === "high" ? 90 : 70}`;
}

//----------------------------------------------------------------------------------------------------------------------
interface Preview {
    readonly coord: Coord;
    readonly sprite: string;
    readonly armed: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
export function computePreview(
    session: Session,
    mouse: Vec2 | null,
    tier: Tier,
    observeArmed: boolean,
    { geometry = DESKTOP_BOARD_GEOMETRY, stagedCoord, symmetricStones }: BoardRenderOptions = {},
): Preview | null {
    if (!session.canSubmitMove()) return null;
    const coord = stagedCoord === undefined ? mouse && geometry.pick(mouse) : stagedCoord;
    if (!coord || !session.match.canPlaceAt(coord)) return null;
    const sprite = probabilityTexture(session.match.currentPlayer, tier, symmetricStones);
    return { coord, sprite, armed: observeArmed };
}

//----------------------------------------------------------------------------------------------------------------------
function drawPreview(
    surface: RenderSurface,
    { coord, sprite, armed }: Preview,
    geometry: BoardGeometry,
    guides: boolean,
): void {
    const { center, stoneSize, reticleSize } = geometry;
    const { x, y } = geometry.world(coord);
    if (guides) {
        const span = (GRID_SIZE - 1) * geometry.pitch;
        const color = withAlpha(armed ? AMBER : CYAN, 0.35);
        surface.drawSprite("pixel", center.x, y, span, 2, { color });
        surface.drawSprite("pixel", x, center.y, 2, span, { color });
    }

    const ghost = armed ? rgba8(246, 210, 139, 170) : withAlpha(WHITE, 0.58);
    const color = armed ? ARMED_TINT : WHITE;
    surface.drawSprite(sprite, x, y, stoneSize, stoneSize, { color: ghost });
    surface.drawSprite("hover_reticle", x, y, reticleSize, reticleSize, { color });
    if (armed) {
        surface.drawSprite("hover_reticle", x, y, reticleSize, reticleSize, { color, blend: "add" });
    }
}

//======================================================================================================================
// Board layers and effects
//======================================================================================================================
interface Position {
    readonly matchId: number;
    readonly turnSeq: number;
    readonly snapshotIndex: number | null;
    readonly geometry: BoardGeometry;
    readonly symmetricStones: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
interface Stone extends Vec2 {
    readonly sprite: string;
}

//----------------------------------------------------------------------------------------------------------------------
export class BoardView {
    private position: Position | null = null;
    private readonly stones: Stone[] = [];
    private lastStone: Stone | null = null;
    private placementElapsed = 0;
    private snapshotElapsed = 0;
    private interactiveHover = false;

    constructor(private readonly wasm: WasmGraphics) {}

    hasInteractiveHover(): boolean {
        return this.interactiveHover;
    }

    render(
        surface: RenderSurface,
        session: Session,
        mouse: Vec2 | null,
        tier: Tier,
        observeArmed: boolean,
        dt: number,
        options: BoardRenderOptions = {},
    ): void {
        const { camera = DEFAULT_CAMERA, geometry = DESKTOP_BOARD_GEOMETRY, symmetricStones = false } = options;
        const { width, height } = DEFAULT_CAMERA;
        const cover = Math.max(camera.width / width, camera.height / height);
        surface.drawSprite("desk_bg", 0, 0, width * cover, height * cover);
        if (session.state === "idle") {
            this.position = null;
            this.interactiveHover = false;
            return;
        }
        if (session.match.config.boardSize !== GRID_SIZE) throw new Error("Unsupported board size");

        const observation = session.observation();
        this.syncPosition(session, observation, dt, geometry, symmetricStones);
        const preview = computePreview(session, mouse, tier, observeArmed, options);
        const tabletop = options.stagedCoord !== undefined;
        const clickableBoard = session.state === "revealing" || (tabletop && session.canSubmitMove());
        this.interactiveHover = clickableBoard ? mouse !== null && geometry.contains(mouse) : preview !== null;

        const { center: { x, y }, size, stoneSize, markerSize } = geometry;
        surface.drawSprite("board_13x13", x, y, size, size);
        for (const stone of this.stones) {
            surface.drawSprite("stone_shadow", stone.x, stone.y, stoneSize, stoneSize);
        }
        for (const stone of this.stones) {
            const diameter = stone === this.lastStone && this.placementElapsed < 0.18
                ? 128 * this.wasm.evalPlacementPop(this.placementElapsed) * (size / BOARD_SIZE)
                : stoneSize;
            surface.drawSprite(stone.sprite, stone.x, stone.y, diameter, diameter);
        }
        if (preview) drawPreview(surface, preview, geometry, tabletop);
        if (observation?.lines.length) this.drawLines(surface, observation.lines, geometry);
        if (this.lastStone) {
            const { x, y } = this.lastStone;
            surface.drawSprite("last_move_marker", x, y, markerSize, markerSize);
        }
        if (observation) {
            const alpha = this.wasm.evalCollapseFlash(this.snapshotElapsed);
            if (alpha > 0) {
                surface.drawSprite("board_surface_only", x, y, size, size, {
                    blend: "add",
                    color: withAlpha(CYAN, alpha),
                });
            }
        }
    }

    private syncPosition(
        session: Session,
        observation: Observation | null,
        dt: number,
        geometry: BoardGeometry,
        symmetricStones: boolean,
    ): void {
        const { matchId, turnSeq, match } = session;
        const snapshotIndex = observation ? session.reveal.snapshotIndex : null;
        const previous = this.position;
        const placed = previous?.matchId !== matchId || previous.turnSeq !== turnSeq;

        // A second snapshot on the same turn restarts the flash but keeps the placement animation running.
        this.placementElapsed = placed ? 0 : this.placementElapsed + dt;
        const sameSnapshot = !placed && previous.snapshotIndex === snapshotIndex;
        this.snapshotElapsed = sameSnapshot ? this.snapshotElapsed + dt : 0;

        // A resize can change cached sprite positions without starting a new animation.
        if (sameSnapshot && previous.symmetricStones === symmetricStones
            && previous.geometry.size === geometry.size
            && previous.geometry.center.x === geometry.center.x
            && previous.geometry.center.y === geometry.center.y) return;
        this.position = { matchId, turnSeq, snapshotIndex, geometry, symmetricStones };

        const last = match.lastMove?.move.coord;
        this.stones.length = 0;
        this.lastStone = null;
        for (let y = 0; y < GRID_SIZE; y++) {
            for (let x = 0; x < GRID_SIZE; x++) {
                const piece = match.board[y][x];
                if (!piece) continue;
                const sprite = observation
                    ? `stone_solid_${observation.colors[y][x]}`
                    : probabilityTexture(piece.player, piece.tier, symmetricStones);
                const stone = { ...geometry.world({ x, y }), sprite };
                this.stones.push(stone);
                if (last?.x === x && last.y === y) this.lastStone = stone;
            }
        }
    }

    private drawLines(surface: RenderSurface, lines: readonly WinningLine[], geometry: BoardGeometry): void {
        const alpha = this.wasm.evalWinPulse(this.snapshotElapsed);
        const thickness = 64 * 0.7 * (geometry.size / BOARD_SIZE);
        for (const line of lines) {
            const { center, length, radians } = geometry.beam(line);
            surface.drawSprite("win_line_glow", center.x, center.y, length, thickness, {
                rotation: radians,
                color: withAlpha(line.color === "black" ? CYAN : AMBER, alpha),
            });
        }
        for (const line of lines) {
            for (let i = 0; i < line.len; i++) {
                const { x, y } = geometry.world(coordAt(line, i));
                const size = geometry.markerSize;
                surface.drawSprite(`win_highlight_${line.color}`, x, y, size, size);
            }
        }
    }
}
