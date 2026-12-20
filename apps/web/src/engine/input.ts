import type { Vec2 } from "../game/boardLayout";
import { type CameraSize, clientToWorld, DEFAULT_CAMERA } from "./viewport";

//======================================================================================================================
// Frame input and key bindings
//======================================================================================================================
export interface InputFrame {
    readonly mouse: Vec2 | null;
    readonly mouseDown: boolean;
    readonly clicked: boolean;
    readonly escape: boolean;
    readonly high: boolean;
    readonly low: boolean;
    readonly toggle: boolean;
    readonly skip: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
const NO_EDGES = {
    clicked: false,
    escape: false,
    high: false,
    low: false,
    toggle: false,
    skip: false,
};

//----------------------------------------------------------------------------------------------------------------------
const KEY_BINDINGS = new Map<string, keyof typeof NO_EDGES>([
    ["Digit1", "high"],
    ["Numpad1", "high"],
    ["Digit2", "low"],
    ["Numpad2", "low"],
    ["KeyO", "toggle"],
    ["Tab", "toggle"],
    ["Space", "skip"],
    ["Escape", "escape"],
]);

//======================================================================================================================
// Canvas pointer and window keyboard input
//======================================================================================================================
export class InputController {
    private readonly listeners = new AbortController();
    private readonly edges = { ...NO_EDGES };
    private mouse: Vec2 | null = null;
    private touchDown: Vec2 | null = null;
    private pointerId: number | null = null;

    constructor(
        private readonly canvas: HTMLCanvasElement,
        private readonly getCamera: () => CameraSize = () => DEFAULT_CAMERA,
    ) {
        const options = { signal: this.listeners.signal };
        canvas.addEventListener("pointermove", this.onMove, options);
        canvas.addEventListener("pointerdown", this.onDown, options);
        canvas.addEventListener("pointerleave", this.onLeave, options);
        canvas.addEventListener("pointerup", this.onRelease, options);
        canvas.addEventListener("pointercancel", this.onRelease, options);
        window.addEventListener("pointerup", this.onRelease, options);
        window.addEventListener("pointercancel", this.onRelease, options);
        window.addEventListener("blur", this.onBlur, options);
        window.addEventListener("keydown", this.onKeyDown, options);
    }

    poll(): InputFrame {
        // A quick touch can fire pointerleave before the next animation frame.
        const mouse = this.touchDown ?? this.mouse;
        const frame = { mouse, mouseDown: this.pointerId !== null, ...this.edges };
        this.touchDown = null;
        Object.assign(this.edges, NO_EDGES);
        return frame;
    }

    dispose(): void {
        this.listeners.abort();
    }

    private accepts(event: PointerEvent): boolean {
        return event.isPrimary !== false && (this.pointerId === null || this.pointerId === event.pointerId);
    }

    private readonly onMove = (event: PointerEvent): void => {
        if (!this.accepts(event)) return;
        const rect = this.canvas.getBoundingClientRect();
        this.mouse = clientToWorld(event.clientX, event.clientY, rect, this.getCamera());
    };

    private readonly onDown = (event: PointerEvent): void => {
        if (event.button !== 0 || !this.accepts(event)) return;
        this.onMove(event);
        this.touchDown = event.pointerType === "touch" ? this.mouse : null;
        this.pointerId = event.pointerId;
        this.edges.clicked = true;
    };

    private readonly onLeave = (event: PointerEvent): void => {
        if (this.accepts(event)) this.mouse = null;
    };

    private readonly onRelease = (event: PointerEvent): void => {
        if (this.accepts(event)) this.pointerId = null;
    };

    private readonly onBlur = (): void => {
        this.pointerId = null;
    };

    private readonly onKeyDown = (event: KeyboardEvent): void => {
        if (event.code === "Tab" || event.code === "Space") event.preventDefault();
        if (event.repeat) return;
        const action = KEY_BINDINGS.get(event.code);
        if (action) this.edges[action] = true;
    };
}
