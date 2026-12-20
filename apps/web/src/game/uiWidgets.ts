import {
    BORDER,
    type Color,
    CYAN,
    DISABLED,
    ELEVATED,
    HOVER,
    type InputFrame,
    MUTED,
    PRESSED,
    PRIMARY,
    type RenderSurface,
    WHITE,
    withAlpha,
} from "../engine";
import type { Vec2 } from "./boardLayout";

//======================================================================================================================
// Widget styles
//======================================================================================================================
export type PanelStyle = "main" | "modal" | "card" | "banner" | "badge";

//----------------------------------------------------------------------------------------------------------------------
export type ButtonStyle = "primary" | "secondary" | "small" | "tier";

//----------------------------------------------------------------------------------------------------------------------
const BUTTONS = {
    primary: { texture: "ui_btn_primary", width: 360, height: 64, font: 32 },
    secondary: { texture: "ui_btn_secondary", width: 220, height: 52, font: 28 },
    small: { texture: "ui_btn_small", width: 136, height: 44, font: 25 },
    tier: { texture: "ui_tier_card", width: 216, height: 136, font: 0 },
};

//======================================================================================================================
// Camera-space widgets
//======================================================================================================================
interface Transform extends Vec2 {
    readonly rotation: number;
    readonly cos: number;
    readonly sin: number;
    readonly mouse: Vec2 | null;
}

//----------------------------------------------------------------------------------------------------------------------
/** Keep the dock axes exact at quarter turns, including points on a button's edge. */
function snapAxis(value: number): number {
    return Math.abs(value) < Number.EPSILON ? 0 : value;
}

//----------------------------------------------------------------------------------------------------------------------
export class UiWidgets {
    private surface!: RenderSurface;
    private frameInput!: InputFrame;
    private hovered = false;
    private transform: Transform | null = null;

    begin(surface: RenderSurface, input: InputFrame): void {
        this.surface = surface;
        this.frameInput = input;
        this.hovered = false;
    }

    get input(): InputFrame {
        return this.frameInput;
    }

    get hoveredInteractive(): boolean {
        return this.hovered;
    }

    withTransform(cx: number, cy: number, rotation: number, draw: () => void): void {
        const previous = this.transform;
        const { x, y } = this.toWorld(cx, cy);
        const angle = (previous?.rotation ?? 0) + rotation;
        const cos = snapAxis(Math.cos(angle));
        const sin = snapAxis(Math.sin(angle));
        const { mouse } = this.input;
        let localMouse: Vec2 | null = null;
        if (mouse) {
            const dx = mouse.x - x;
            const dy = mouse.y - y;
            localMouse = { x: dx * cos + dy * sin, y: -dx * sin + dy * cos };
        }
        this.transform = { x, y, rotation: angle, cos, sin, mouse: localMouse };
        try {
            draw();
        } finally {
            this.transform = previous;
        }
    }

    panel(style: PanelStyle, x: number, y: number, accent: Color | null = null): void {
        switch (style) {
            case "main": return this.sprite("ui_panel_main", x, y, 520, 940);
            case "modal": return this.sprite("ui_panel_modal", x, y, 640, 520);
            case "banner": return this.sprite("ui_panel_banner", x, y, 860, 64);
            case "card": return this.framed("ui_panel_card", x, y, 460, 124, ELEVATED, accent);
            case "badge": return this.pill(x, y, 148, accent);
        }
    }

    pill(x: number, y: number, width: number, accent: Color | null = null): void {
        this.framed("ui_badge_pill", x, y, width, 30, PRESSED, accent);
    }

    button(
        style: ButtonStyle,
        x: number, y: number,
        text: string,
        enabled: boolean,
        accent: Color | null = null,
    ): boolean {
        const { texture, width, height, font } = BUTTONS[style];
        const clicked = this.buttonFrame(texture, x, y, width, height, enabled, accent);
        if (font && text.length) {
            const maxHeight = (width - 24) / (0.6 * text.length);
            const ink = enabled ? accent ?? PRIMARY : MUTED;
            this.label(text, x, y, Math.min(font, maxHeight), ink);
        }
        return clicked;
    }

    circleButton(x: number, y: number, diameter: number, enabled: boolean, accent: Color | null = null): boolean {
        return this.buttonFrame("ui_circle_btn", x, y, diameter, diameter, enabled, accent, "circle");
    }

    obsButton(
        x: number, y: number,
        width: number, height: number,
        enabled: boolean,
        accent: Color | null = null,
    ): boolean {
        return this.buttonFrame("ui_obs_btn", x, y, width, height, enabled, accent);
    }

    dockBar(
        x: number, y: number,
        width: number, height: number,
        fill: Color,
        accent: Color | null = null,
    ): void {
        this.framed("ui_dock_bar", x, y, width, height, fill, accent);
    }

    label(text: string, x: number, y: number, height: number, color: Color): void {
        if (!text.length) return;
        if (!this.transform) return this.surface.drawText(text, x, y, height, color);
        const center = this.toWorld(x, y);
        this.surface.drawText(text, center.x, center.y, height, color, this.transform.rotation);
    }

    sprite(textureId: string, x: number, y: number, width: number, height: number, color: Color = WHITE): void {
        if (!this.transform) return this.surface.drawSprite(textureId, x, y, width, height, { color });
        const center = this.toWorld(x, y);
        this.surface.drawSprite(textureId, center.x, center.y, width, height, {
            color, rotation: this.transform.rotation,
        });
    }

    rect(x: number, y: number, width: number, height: number, color: Color): void {
        this.sprite("pixel", x, y, width, height, color);
    }

    private toWorld(x: number, y: number): Vec2 {
        if (!this.transform) return { x, y };
        const { x: cx, y: cy, cos, sin } = this.transform;
        return { x: cx + x * cos - y * sin, y: cy + x * sin + y * cos };
    }

    private buttonFrame(
        textureId: string,
        x: number, y: number,
        width: number, height: number,
        enabled: boolean,
        accent: Color | null,
        shape: "rect" | "circle" = "rect",
    ): boolean {
        const mouse = this.transform ? this.transform.mouse : this.input.mouse;
        let over = false;
        if (enabled && mouse) {
            const dx = mouse.x - x;
            const dy = mouse.y - y;
            over = shape === "circle"
                ? dx * dx + dy * dy <= (width / 2) ** 2
                : Math.abs(dx) <= width / 2 && Math.abs(dy) <= height / 2;
        }
        if (over) this.hovered = true;

        const fill = !enabled ? DISABLED : over && this.input.mouseDown ? PRESSED : over ? HOVER : ELEVATED;
        const edge = enabled ? accent ?? (over ? CYAN : null) : null;
        this.framed(textureId, x, y, width, height, fill, edge);
        return over && this.input.clicked;
    }

    private framed(
        textureId: string,
        x: number, y: number,
        width: number, height: number,
        fill: Color,
        accent: Color | null,
    ): void {
        const inset = accent ? 4 : 3;
        const edge = accent ?? withAlpha(BORDER, fill.a);
        this.sprite(textureId, x, y, width, height, edge);
        this.sprite(textureId, x, y, width - inset, height - inset, fill);
    }
}
