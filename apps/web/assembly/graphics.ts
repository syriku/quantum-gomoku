//======================================================================================================================
// Camera and vertex buffer
//======================================================================================================================
let halfWidth: f32 = 960.0;

//----------------------------------------------------------------------------------------------------------------------
let halfHeight: f32 = 540.0;

//----------------------------------------------------------------------------------------------------------------------
export function setCameraSize(width: f32, height: f32): void {
    if (!(width > 0 && height > 0)) return;
    halfWidth = width * 0.5;
    halfHeight = height * 0.5;
}

//----------------------------------------------------------------------------------------------------------------------
const MAX_QUADS = 2048;

//----------------------------------------------------------------------------------------------------------------------
const VERTEX_FLOAT_STRIDE = 8;

//----------------------------------------------------------------------------------------------------------------------
const VERTEX_BYTES = VERTEX_FLOAT_STRIDE * sizeof<f32>();

//----------------------------------------------------------------------------------------------------------------------
const VERTEX_BUFFER = memory.data(MAX_QUADS * 4 * VERTEX_BYTES);

//----------------------------------------------------------------------------------------------------------------------
let quadCount: i32 = 0;

//----------------------------------------------------------------------------------------------------------------------
export function version(): i32 {
    return 1;
}

//----------------------------------------------------------------------------------------------------------------------
export function getVertexBufferPtr(): usize {
    return VERTEX_BUFFER;
}

//----------------------------------------------------------------------------------------------------------------------
export function getMaxQuads(): i32 {
    return MAX_QUADS;
}

//----------------------------------------------------------------------------------------------------------------------
export function getVertexFloatStride(): i32 {
    return VERTEX_FLOAT_STRIDE;
}

//----------------------------------------------------------------------------------------------------------------------
export function beginBatch(): void {
    quadCount = 0;
}

//----------------------------------------------------------------------------------------------------------------------
export function getQuadCount(): i32 {
    return quadCount;
}

//======================================================================================================================
// Textured quads
//======================================================================================================================
function writeVertex(
    ptr: usize,
    x: f32, y: f32,
    u: f32, v: f32,
    r: f32, g: f32, b: f32, a: f32,
): void {
    // Camera space points down, while positive WebGL Y points up.
    store<f32>(ptr, x / halfWidth);
    store<f32>(ptr, -y / halfHeight, 4);
    store<f32>(ptr, u, 8);
    store<f32>(ptr, v, 12);
    store<f32>(ptr, r, 16);
    store<f32>(ptr, g, 20);
    store<f32>(ptr, b, 24);
    store<f32>(ptr, a, 28);
}

//----------------------------------------------------------------------------------------------------------------------
export function pushQuad(
    cx: f32, cy: f32,
    width: f32, height: f32,
    radians: f32,
    u0: f32, v0: f32, u1: f32, v1: f32,
    r: f32, g: f32, b: f32, a: f32,
): i32 {
    if (quadCount >= MAX_QUADS) return -1;

    // Rotate the two half-axes once, then combine them in TL, TR, BR, BL order.
    Mathf.sincos(radians);
    const rightX = width * 0.5 * Mathf.sincos_cos;
    const rightY = width * 0.5 * Mathf.sincos_sin;
    const downX = -height * 0.5 * Mathf.sincos_sin;
    const downY = height * 0.5 * Mathf.sincos_cos;
    const ptr = VERTEX_BUFFER + quadCount * 4 * VERTEX_BYTES;
    writeVertex(ptr, cx - rightX - downX, cy - rightY - downY, u0, v0, r, g, b, a);
    writeVertex(ptr + VERTEX_BYTES, cx + rightX - downX, cy + rightY - downY, u1, v0, r, g, b, a);
    writeVertex(ptr + 2 * VERTEX_BYTES, cx + rightX + downX, cy + rightY + downY, u1, v1, r, g, b, a);
    writeVertex(ptr + 3 * VERTEX_BYTES, cx - rightX + downX, cy - rightY + downY, u0, v1, r, g, b, a);
    return quadCount++;
}

//----------------------------------------------------------------------------------------------------------------------
export function pushGlyphQuad(
    cx: f32, cy: f32,
    width: f32, height: f32,
    charCode: i32,
    r: f32, g: f32, b: f32, a: f32,
): i32 {
    if (charCode <= 32 || charCode > 126) return -1;

    // The space occupies the first cell even though it emits no vertices.
    const cell = charCode - 32;
    const col = f32(cell % 16);
    const row = f32(cell / 16);
    return pushQuad(
        cx, cy, width, height, 0,
        col / 16, row / 6, (col + 1) / 16, (row + 1) / 6,
        r, g, b, a,
    );
}

//======================================================================================================================
// Placement, collapse and winning line effects
//======================================================================================================================
export function evalPlacementPop(elapsed: f32): f32 {
    if (elapsed <= 0) return 0.4;
    if (elapsed >= 0.18) return 0.54;

    // easeOutBack overshoots the final scale before settling.
    const overshoot: f32 = 1.70158;
    const t = elapsed / 0.18 - 1;
    return 0.54 + 0.14 * t * t * ((overshoot + 1) * t + overshoot);
}

//----------------------------------------------------------------------------------------------------------------------
export function evalCollapseFlash(elapsed: f32): f32 {
    if (elapsed <= 0) return 0.32;
    if (elapsed >= 0.32) return 0;
    return 0.32 * (1 - Mathf.sin(elapsed / 0.32 * Mathf.PI / 2));
}

//----------------------------------------------------------------------------------------------------------------------
export function evalWinPulse(elapsed: f32): f32 {
    const period: f32 = 1.6;
    const phase = (elapsed % period) / period;
    return 0.68 + 0.16 * (1 - Mathf.cos(2 * Mathf.PI * phase));
}

//======================================================================================================================
// Board picking in camera space
//======================================================================================================================
export function pickBoardCell(worldX: f32, worldY: f32): i32 {
    const gridSize = 13;
    const centerX: f64 = -290;
    const centerY: f64 = 16;
    const size: f64 = 910;
    const scale = size / 1024;
    const pitch = 72 * scale;
    const radius = pitch * 0.48;
    const inset = size / 2 - 80 * scale;
    const originX = centerX - inset;
    const originY = centerY - inset;

    // Check the frame before converting to integer indices, including for NaN and infinity.
    if (!(Math.abs(worldX - centerX) <= size / 2 && Math.abs(worldY - centerY) <= size / 2)) return -1;
    const x = i32(Math.floor((worldX - originX) / pitch + 0.5));
    const y = i32(Math.floor((worldY - originY) / pitch + 0.5));
    if (x < 0 || y < 0 || x >= gridSize || y >= gridSize) return -1;

    const dx = worldX - (originX + x * pitch);
    const dy = worldY - (originY + y * pitch);
    return dx * dx + dy * dy <= radius * radius ? y * gridSize + x : -1;
}
