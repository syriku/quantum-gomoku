import { expect, test, vi } from "vitest";
import { detectDefaultPlayMode, type DeviceEnvironment, readBrowserEnvironment } from "./playMode";

//======================================================================================================================
// Play mode detection
//======================================================================================================================
const desktop: DeviceEnvironment = {
    search: "",
    userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)",
    platform: "Win32",
    maxTouchPoints: 0,
    coarsePointer: false,
    noHover: false,
};

//----------------------------------------------------------------------------------------------------------------------
test.each([
    { device: "desktop PC", env: {}, mode: "desktop" },
    { device: "Windows touch laptop", env: { maxTouchPoints: 10 }, mode: "desktop" },
    { device: "tablet with hover", env: { coarsePointer: true }, mode: "desktop" },
    { device: "fine pointer without hover", env: { noHover: true }, mode: "desktop" },
    { device: "touch-primary tablet", env: { coarsePointer: true, noHover: true }, mode: "tabletop" },
    { device: "Mac", env: { userAgent: "Macintosh", platform: "MacIntel", maxTouchPoints: 1 }, mode: "desktop" },
    { device: "iPadOS desktop UA", env: { userAgent: "Macintosh", maxTouchPoints: 5 }, mode: "tabletop" },
    { device: "iPadOS platform", env: { platform: "MacIntel", maxTouchPoints: 2 }, mode: "tabletop" },
    { device: "iPad", env: { userAgent: "Mozilla/5.0 (iPad; CPU OS 12_5)" }, mode: "tabletop" },
    { device: "iPhone", env: { userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0)" }, mode: "tabletop" },
    { device: "iPod", env: { userAgent: "iPod touch" }, mode: "tabletop" },
    { device: "Android tablet", env: { userAgent: "Mozilla/5.0 (Linux; Android 14; SM-X710)" }, mode: "tabletop" },
    { device: "Android phone", env: { userAgent: "Android Mobile" }, mode: "tabletop" },
    { device: "Android hint", env: { userAgentData: { platform: "Android", mobile: false } }, mode: "tabletop" },
    { device: "mobile hint", env: { userAgentData: { mobile: true } }, mode: "tabletop" },
    { device: "desktop override", env: { search: "?local=1&mode=desktop", userAgent: "iPad" }, mode: "desktop" },
    { device: "tabletop override", env: { search: "?mode=tabletop" }, mode: "tabletop" },
    { device: "invalid override", env: { search: "?mode=other", userAgent: "iPhone" }, mode: "tabletop" },
])("selects $mode for $device", ({ env, mode }) => {
    expect(detectDefaultPlayMode({ ...desktop, ...env })).toBe(mode);
});

//----------------------------------------------------------------------------------------------------------------------
test("reads the current URL, client hints and primary input media queries", () => {
    const userAgentData = { platform: "Linux", mobile: false };
    vi.stubGlobal("window", {
        location: { search: "?local=1" },
        navigator: { ...desktop, userAgentData },
        matchMedia: (query: string) => ({ matches: ["(pointer: coarse)", "(hover: none)"].includes(query) }),
    });
    try {
        expect(readBrowserEnvironment()).toEqual({
            ...desktop, search: "?local=1", userAgentData, coarsePointer: true, noHover: true,
        });
    } finally {
        vi.unstubAllGlobals();
    }
});
