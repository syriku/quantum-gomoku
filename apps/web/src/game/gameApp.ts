import {
    type AssetRegistry,
    computeTabletopCamera,
    DEFAULT_CAMERA,
    InputController,
    loadAssets,
    loadWasmGraphics,
    type WasmGraphics,
    WebGLRenderer,
} from "../engine";
import { DEFAULT_CONFIG } from "@quantum/rules";
import { BoardView } from "./boardView";
import { detectDefaultPlayMode, type PlayMode, readBrowserEnvironment } from "./playMode";
import { Session } from "./session";
import { UiView } from "./uiView";
import { UiWidgets } from "./uiWidgets";

//======================================================================================================================
// Browser lifecycle
//======================================================================================================================
export interface GameAppOptions {
    startLocal?: boolean;
    playMode?: PlayMode;
    baseUrl?: string;
    onError?: (error: Error) => void;
    /** Cancel initialization if the host unmounts before create() resolves. */
    signal?: AbortSignal;
}

//----------------------------------------------------------------------------------------------------------------------
function releaseContext(canvas: HTMLCanvasElement, gl: WebGL2RenderingContext): void {
    // A live canvas may be reused by React. Losing its context would also invalidate the next mount.
    if (!canvas.isConnected && !gl.isContextLost()) gl.getExtension("WEBGL_lose_context")?.loseContext();
}

//----------------------------------------------------------------------------------------------------------------------
export class GameApp {
    private readonly session = new Session();
    private readonly widgets = new UiWidgets();
    private readonly ui: UiView;
    private readonly board: BoardView;
    private readonly renderer: WebGLRenderer;
    private readonly input: InputController;
    private disposed = false;
    private frameId: number | null = null;
    private lastTime: number | null = null;

    private constructor(
        private readonly canvas: HTMLCanvasElement,
        private readonly gl: WebGL2RenderingContext,
        private readonly assets: AssetRegistry,
        wasm: WasmGraphics,
        playMode: PlayMode,
        private readonly onError?: (error: Error) => void,
    ) {
        this.ui = new UiView(playMode);
        this.board = new BoardView(wasm);
        this.renderer = new WebGLRenderer(gl, wasm, assets);
        this.input = new InputController(canvas, () => this.measureCanvas().camera);
        canvas.addEventListener("webglcontextlost", this.onContextLost);
    }

    static async create(canvas: HTMLCanvasElement, options: GameAppOptions = {}): Promise<GameApp> {
        const { baseUrl = "./", signal } = options;
        const base = baseUrl.endsWith("/") ? baseUrl : `${baseUrl}/`;
        signal?.throwIfAborted();
        const gl = canvas.getContext("webgl2", { alpha: false, antialias: false, depth: false });
        if (!gl) throw new Error("WebGL 2 is unavailable. Enable hardware acceleration or try another browser.");

        const cancel = () => releaseContext(canvas, gl);
        signal?.addEventListener("abort", cancel, { once: true });
        let assets: AssetRegistry | undefined;
        let app: GameApp | undefined;
        try {
            const wasm = await loadWasmGraphics(`${base}wasm/graphics.wasm`);
            signal?.throwIfAborted();
            assets = await loadAssets(gl, base);
            signal?.throwIfAborted();
            if (gl.isContextLost()) throw new Error("WebGL context lost while loading. Reload to try again.");

            const playMode = options.playMode ?? detectDefaultPlayMode(readBrowserEnvironment());
            app = new GameApp(canvas, gl, assets, wasm, playMode, options.onError);
            const startLocal = options.startLocal
                ?? new URLSearchParams(window.location.search).get("local") === "1";
            if (startLocal) app.session.startLocal(DEFAULT_CONFIG, null);
            app.frameId = requestAnimationFrame(app.frame);
            return app;
        } catch (error) {
            if (app) {
                app.dispose();
            } else {
                assets?.dispose();
                releaseContext(canvas, gl);
            }
            throw error;
        } finally {
            signal?.removeEventListener("abort", cancel);
        }
    }

    dispose(): void {
        if (this.disposed) return;
        this.disposed = true;
        if (this.frameId !== null) cancelAnimationFrame(this.frameId);
        this.canvas.removeEventListener("webglcontextlost", this.onContextLost);
        this.input.dispose();
        this.canvas.style.cursor = "default";
        this.session.leave();
        this.renderer.dispose();
        this.assets.dispose();
        releaseContext(this.canvas, this.gl);
    }

    private readonly onContextLost = (event: Event): void => {
        event.preventDefault();
        this.dispose();
        this.onError?.(new Error("WebGL context lost. Reload the page to restart the game."));
    };

    private readonly frame = (now: number): void => {
        if (this.disposed) return;
        const dt = Math.max(0, Math.min(0.25, (now - (this.lastTime ?? now)) / 1000));
        this.lastTime = now;
        try {
            this.draw(dt);
            this.frameId = requestAnimationFrame(this.frame);
        } catch (error) {
            this.dispose();
            if (!this.onError) throw error;
            this.onError(error instanceof Error ? error : new Error(String(error)));
        }
    };

    private measureCanvas() {
        const bounds = this.canvas.getBoundingClientRect();
        const ratio = window.devicePixelRatio || 1;
        const width = Math.max(1, Math.round(bounds.width * ratio));
        const height = Math.max(1, Math.round(bounds.height * ratio));
        const camera = this.ui.playMode === "desktop" ? DEFAULT_CAMERA : computeTabletopCamera(width, height);
        return { width, height, camera };
    }

    private draw(dt: number): void {
        const { canvas, renderer, session, widgets, ui, board } = this;
        const { width, height, camera } = this.measureCanvas();
        if (canvas.width !== width) canvas.width = width;
        if (canvas.height !== height) canvas.height = height;

        session.tick(dt);
        const input = this.input.poll();
        if (ui.playMode === "desktop") renderer.beginFrame(width, height);
        else renderer.beginFrame(width, height, camera);
        widgets.begin(renderer, input);
        ui.frame(widgets, session, options => {
            board.render(renderer, session, input.mouse, ui.tier, ui.observeArmed, dt, options);
        }, dt, camera);
        renderer.endFrame();

        const cursor = widgets.hoveredInteractive || board.hasInteractiveHover() ? "pointer" : "default";
        if (canvas.style.cursor !== cursor) canvas.style.cursor = cursor;
    }
}
