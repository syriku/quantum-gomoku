import { useEffect, useRef, useState } from "react";
import { GameApp } from "./game/gameApp";

//======================================================================================================================
// WebGL host
//======================================================================================================================
export default function App() {
    const canvasRef = useRef<HTMLCanvasElement>(null);
    const [status, setStatus] = useState<"loading" | "ready" | Error>("loading");

    useEffect(() => {
        const canvas = canvasRef.current!;
        const controller = new AbortController();
        const { signal } = controller;
        let game: GameApp | undefined;

        function onError(reason: unknown): void {
            if (signal.aborted) return;
            setStatus(reason instanceof Error ? reason : new Error(String(reason)));
        }

        // StrictMode cleans up its first effect before this microtask can start a second set of downloads.
        queueMicrotask(async () => {
            if (signal.aborted) return;
            try {
                game = await GameApp.create(canvas, { signal, onError });
                if (signal.aborted) game.dispose();
                else setStatus("ready");
            } catch (reason) {
                onError(reason);
            }
        });

        return () => {
            controller.abort();
            game?.dispose();
        };
    }, []);

    return (
        <>
            <canvas ref={canvasRef} aria-label="Quantum Gomoku, local two-player game" />
            {status !== "ready" && (
                <div className="overlay" role={status === "loading" ? "status" : "alert"}>
                    <h1><span>Quantum</span> Gomoku</h1>
                    <p>{status === "loading" ? "Loading game..." : status.message}</p>
                </div>
            )}
        </>
    );
}
