//======================================================================================================================
// Device capabilities and play mode selection
//======================================================================================================================
export type PlayMode = "desktop" | "tabletop";

//----------------------------------------------------------------------------------------------------------------------
export interface DeviceEnvironment {
    readonly search?: string;
    readonly userAgent: string;
    readonly platform: string;
    readonly maxTouchPoints: number;
    readonly userAgentData?: { readonly platform?: string; readonly mobile?: boolean };
    readonly coarsePointer: boolean;
    readonly noHover: boolean;
}

//----------------------------------------------------------------------------------------------------------------------
export function detectDefaultPlayMode(env: DeviceEnvironment): PlayMode {
    const override = new URLSearchParams(env.search).get("mode");
    if (override === "tabletop" || override === "desktop") return override;

    const { userAgent, platform, maxTouchPoints, userAgentData } = env;
    if (/iPad|iPhone|iPod/i.test(userAgent)) return "tabletop";
    if ((/Macintosh/i.test(userAgent) || platform === "MacIntel") && maxTouchPoints > 1) return "tabletop";
    if (userAgentData?.platform === "Android" || /Android/i.test(userAgent)) return "tabletop";
    if (userAgentData?.mobile === true) return "tabletop";
    return env.coarsePointer && env.noHover ? "tabletop" : "desktop";
}

//----------------------------------------------------------------------------------------------------------------------
export function readBrowserEnvironment(): DeviceEnvironment {
    const nav: Navigator & Pick<DeviceEnvironment, "userAgentData"> = window.navigator ?? globalThis.navigator;
    return {
        search: window.location.search,
        userAgent: nav?.userAgent ?? "",
        platform: nav?.platform ?? "",
        maxTouchPoints: nav?.maxTouchPoints ?? 0,
        userAgentData: nav?.userAgentData,
        coarsePointer: window.matchMedia?.("(pointer: coarse)").matches ?? false,
        noHover: window.matchMedia?.("(hover: none)").matches ?? false,
    };
}
