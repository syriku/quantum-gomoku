import type { Vec2 } from "../game/boardLayout";

//======================================================================================================================
// Camera and letterboxing
//======================================================================================================================
export const CAMERA_WIDTH = 1920;

//----------------------------------------------------------------------------------------------------------------------
export const CAMERA_HEIGHT = 1080;

//----------------------------------------------------------------------------------------------------------------------
export const HALF_CAMERA_WIDTH = CAMERA_WIDTH / 2;

//----------------------------------------------------------------------------------------------------------------------
export const HALF_CAMERA_HEIGHT = CAMERA_HEIGHT / 2;

//----------------------------------------------------------------------------------------------------------------------
export interface CameraSize {
    readonly width: number;
    readonly height: number;
}

//----------------------------------------------------------------------------------------------------------------------
export const DEFAULT_CAMERA: CameraSize = Object.freeze({ width: CAMERA_WIDTH, height: CAMERA_HEIGHT });

//----------------------------------------------------------------------------------------------------------------------
export function computeTabletopCamera(canvasWidth: number, canvasHeight: number): CameraSize {
    const shortSide = Math.min(canvasWidth, canvasHeight);
    const longSide = Math.max(canvasWidth, canvasHeight);
    const aspect = Math.max(1, Math.min(2.25, longSide / shortSide || 1));
    const longEdge = Math.round(CAMERA_HEIGHT * aspect);
    return canvasWidth < canvasHeight
        ? { width: CAMERA_HEIGHT, height: longEdge }
        : { width: longEdge, height: CAMERA_HEIGHT };
}

//----------------------------------------------------------------------------------------------------------------------
export interface ViewportRect extends CameraSize {
    readonly x: number;
    readonly y: number;
}

//----------------------------------------------------------------------------------------------------------------------
function fitCamera(width: number, height: number, camera: CameraSize): CameraSize {
    return {
        width: Math.min(width, height * camera.width / camera.height),
        height: Math.min(height, width * camera.height / camera.width),
    };
}

//----------------------------------------------------------------------------------------------------------------------
export function computeViewport(width: number, height: number, camera = DEFAULT_CAMERA): ViewportRect {
    width = Math.floor(width);
    height = Math.floor(height);
    if (!(width > 0 && height > 0)) return { x: 0, y: 0, width: 0, height: 0 };

    const fit = fitCamera(width, height, camera);
    const w = Math.round(fit.width);
    const h = Math.round(fit.height);
    return {
        x: Math.floor((width - w) / 2),
        y: Math.floor((height - h) / 2),
        width: w,
        height: h,
    };
}

//======================================================================================================================
// Pointer coordinates
//======================================================================================================================
export function clientToWorld(
    clientX: number,
    clientY: number,
    rect: { left: number; top: number; width: number; height: number },
    camera = DEFAULT_CAMERA,
): Vec2 | null {
    if (!(rect.width > 0 && rect.height > 0)) return null;

    // CSS pixels can be fractional. Only the framebuffer viewport needs integer bounds.
    const fit = fitCamera(rect.width, rect.height, camera);
    const x = (clientX - (rect.left + rect.width / 2)) / (fit.width / 2);
    const y = (clientY - (rect.top + rect.height / 2)) / (fit.height / 2);
    if (!(Math.abs(x) <= 1 && Math.abs(y) <= 1)) return null;

    return { x: x * camera.width / 2, y: y * camera.height / 2 };
}
