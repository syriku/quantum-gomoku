import type { AssetRegistry } from "./assets";
import { BACKGROUND, type Color, WHITE } from "./color";
import { computeViewport, DEFAULT_CAMERA } from "./viewport";
import type { WasmGraphics } from "./wasmGraphics";

//======================================================================================================================
// Camera-space drawing
//======================================================================================================================
export type BlendMode = "alpha" | "add";

//----------------------------------------------------------------------------------------------------------------------
export interface SpriteOptions {
    /** Clockwise radians about the sprite center. */
    readonly rotation?: number;
    readonly color?: Color;
    readonly blend?: BlendMode;
}

//----------------------------------------------------------------------------------------------------------------------
export interface RenderSurface {
    drawSprite(
        textureId: string,
        x: number, y: number,
        width: number, height: number,
        options?: SpriteOptions,
    ): void;

    drawText(text: string, x: number, y: number, height: number, color?: Color, rotation?: number): void;

    getTextureSize(textureId: string): { readonly width: number; readonly height: number };
}

//======================================================================================================================
// WebGL 2 shaders and quad layout
//======================================================================================================================
const VERTEX_SHADER = `#version 300 es
layout(location = 0) in vec2 a_pos;
layout(location = 1) in vec2 a_uv;
layout(location = 2) in vec4 a_color;

out vec2 v_uv;
out vec4 v_color;

void main() {
    gl_Position = vec4(a_pos, 0.0, 1.0);
    v_uv = a_uv;
    v_color = a_color;
}
`;

//----------------------------------------------------------------------------------------------------------------------
const FRAGMENT_SHADER = `#version 300 es
precision highp float;

uniform sampler2D u_tex;
in vec2 v_uv;
in vec4 v_color;
out vec4 fragColor;

void main() {
    fragColor = texture(u_tex, v_uv) * v_color;
}
`;

//----------------------------------------------------------------------------------------------------------------------
const VERTEX_BYTES = 8 * Float32Array.BYTES_PER_ELEMENT;

//----------------------------------------------------------------------------------------------------------------------
function quadIndices(maxQuads: number): Uint16Array {
    const indices = new Uint16Array(maxQuads * 6);
    for (let i = 0; i < maxQuads; i++) {
        const v = i * 4;
        indices.set([v, v + 1, v + 2, v, v + 2, v + 3], i * 6);
    }
    return indices;
}

//======================================================================================================================
// WASM-backed sprite and text batches
//======================================================================================================================
export class WebGLRenderer implements RenderSurface {
    private readonly program: WebGLProgram;
    private readonly shaders: WebGLShader[] = [];
    private readonly vao: WebGLVertexArrayObject;
    private readonly vertexBuffer: WebGLBuffer;
    private readonly indexBuffer: WebGLBuffer;
    private textureId: string | null = null;
    private blend: BlendMode | null = null;

    constructor(
        private readonly gl: WebGL2RenderingContext,
        private readonly wasm: WasmGraphics,
        private readonly assets: AssetRegistry,
    ) {
        this.program = gl.createProgram();
        this.vao = gl.createVertexArray();
        this.vertexBuffer = gl.createBuffer();
        this.indexBuffer = gl.createBuffer();
        try {
            if (!this.program || !this.vao || !this.vertexBuffer || !this.indexBuffer) {
                throw new Error("Failed to allocate WebGL renderer resources");
            }
            this.attachShader(gl.VERTEX_SHADER, VERTEX_SHADER);
            this.attachShader(gl.FRAGMENT_SHADER, FRAGMENT_SHADER);
            gl.linkProgram(this.program);
            if (!gl.getProgramParameter(this.program, gl.LINK_STATUS)) {
                throw new Error(`Failed to link WebGL program: ${gl.getProgramInfoLog(this.program)}`);
            }
            gl.useProgram(this.program);
            gl.uniform1i(gl.getUniformLocation(this.program, "u_tex"), 0);

            gl.bindVertexArray(this.vao);
            gl.bindBuffer(gl.ARRAY_BUFFER, this.vertexBuffer);
            gl.bufferData(gl.ARRAY_BUFFER, wasm.maxQuads * 4 * VERTEX_BYTES, gl.DYNAMIC_DRAW);
            gl.enableVertexAttribArray(0);
            gl.enableVertexAttribArray(1);
            gl.enableVertexAttribArray(2);
            gl.vertexAttribPointer(0, 2, gl.FLOAT, false, VERTEX_BYTES, 0);
            gl.vertexAttribPointer(1, 2, gl.FLOAT, false, VERTEX_BYTES, 2 * Float32Array.BYTES_PER_ELEMENT);
            gl.vertexAttribPointer(2, 4, gl.FLOAT, false, VERTEX_BYTES, 4 * Float32Array.BYTES_PER_ELEMENT);

            gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.indexBuffer);
            gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, quadIndices(wasm.maxQuads), gl.STATIC_DRAW);
            gl.bindVertexArray(null);
        } catch (error) {
            this.dispose();
            throw error;
        }
    }

    beginFrame(canvasWidth: number, canvasHeight: number, camera = DEFAULT_CAMERA): void {
        const { gl, wasm } = this;
        wasm.setCameraSize(camera.width, camera.height);
        gl.disable(gl.SCISSOR_TEST);
        gl.clearColor(BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, BACKGROUND.a);
        gl.clear(gl.COLOR_BUFFER_BIT);
        const { x, y, width, height } = computeViewport(canvasWidth, canvasHeight, camera);
        gl.viewport(x, y, width, height);
        gl.enable(gl.BLEND);
        gl.useProgram(this.program);
        gl.bindVertexArray(this.vao);
        gl.bindBuffer(gl.ARRAY_BUFFER, this.vertexBuffer);
        gl.activeTexture(gl.TEXTURE0);

        this.textureId = null;
        this.blend = null;
        wasm.beginBatch();
    }

    drawSprite(
        textureId: string,
        x: number, y: number,
        width: number, height: number,
        options?: SpriteOptions,
    ): void {
        this.prepareBatch(textureId, options?.blend ?? "alpha");
        const { r, g, b, a } = options?.color ?? WHITE;
        this.wasm.pushQuad(x, y, width, height, options?.rotation ?? 0, 0, 0, 1, 1, r, g, b, a);
    }

    drawText(text: string, x: number, y: number, height: number, color: Color = WHITE, rotation = 0): void {
        const printable = text.replace(/[^\x20-\x7e]/g, "");
        const cellWidth = height * (24 / 40);
        const firstCenter = x - (printable.length - 1) * cellWidth / 2;
        const cos = rotation === 0 ? 1 : Math.cos(rotation);
        const sin = rotation === 0 ? 0 : Math.sin(rotation);
        const { r, g, b, a } = color;
        for (let i = 0; i < printable.length; i++) {
            const code = printable.charCodeAt(i);
            if (code === 32) continue;
            this.prepareBatch("ui_font", "alpha");
            if (rotation === 0) {
                this.wasm.pushGlyphQuad(firstCenter + i * cellWidth, y, cellWidth, height, code, r, g, b, a);
                continue;
            }

            const localX = (i - (printable.length - 1) / 2) * cellWidth;
            const gx = x + localX * cos;
            const gy = y + localX * sin;
            const col = (code - 32) % 16;
            const row = Math.floor((code - 32) / 16);
            this.wasm.pushQuad(
                gx, gy, cellWidth, height, rotation,
                col / 16, row / 6, (col + 1) / 16, (row + 1) / 6,
                r, g, b, a,
            );
        }
    }

    getTextureSize(textureId: string): { readonly width: number; readonly height: number } {
        return this.assets.getSize(textureId);
    }

    endFrame(): void {
        this.flush();
    }

    dispose(): void {
        const { gl } = this;
        gl.useProgram(null);
        gl.deleteVertexArray(this.vao);
        gl.deleteBuffer(this.vertexBuffer);
        gl.deleteBuffer(this.indexBuffer);
        for (const shader of this.shaders) gl.deleteShader(shader);
        gl.deleteProgram(this.program);
    }

    private attachShader(type: number, source: string): void {
        const { gl } = this;
        const shader = gl.createShader(type);
        if (!shader) throw new Error("Failed to create WebGL shader");
        this.shaders.push(shader);
        gl.shaderSource(shader, source);
        gl.compileShader(shader);
        if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
            throw new Error(`Failed to compile WebGL shader: ${gl.getShaderInfoLog(shader)}`);
        }
        gl.attachShader(this.program, shader);
    }

    private prepareBatch(textureId: string, blend: BlendMode): void {
        const { gl, wasm } = this;
        if (textureId === this.textureId && blend === this.blend && wasm.getQuadCount() < wasm.maxQuads) return;

        this.flush();
        if (textureId !== this.textureId) {
            gl.bindTexture(gl.TEXTURE_2D, this.assets.get(textureId).texture);
            this.textureId = textureId;
        }
        if (blend !== this.blend) {
            gl.blendFunc(gl.SRC_ALPHA, blend === "add" ? gl.ONE : gl.ONE_MINUS_SRC_ALPHA);
            this.blend = blend;
        }
    }

    private flush(): void {
        const { gl, wasm } = this;
        const count = wasm.getQuadCount();
        if (count === 0) return;

        gl.bufferSubData(gl.ARRAY_BUFFER, 0, wasm.vertexDataView());
        gl.drawElements(gl.TRIANGLES, count * 6, gl.UNSIGNED_SHORT, 0);
        wasm.beginBatch();
    }
}
