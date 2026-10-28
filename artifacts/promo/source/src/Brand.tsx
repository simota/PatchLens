import React from "react";
import { AbsoluteFill, Img, staticFile, useCurrentFrame } from "remotion";
import { C, EN, JP } from "./theme";
import { A1, OPENING_END, SHOT_W, SHOT_X, SHOT_Y, shotTransform } from "./Opening";
import { Crosshair, Grain, Reveal, easeInOut, prog, usePop } from "./kit";

// Brand reveal (165-255): the A1 rectangle expands into the cream canvas.
export const Brand: React.FC = () => {
  const f = useCurrentFrame();
  const s0 = SHOT_W / 1440;
  const { zoom, drop } = shotTransform(OPENING_END);
  const ox = SHOT_X + SHOT_W / 2, oy = SHOT_Y + 900 * s0; // transform origin: 50% 100%
  const map = (px: number, py: number) => [ox + (px * s0 - SHOT_W / 2) * zoom, oy + (py * s0 - 900 * s0) * zoom + drop];
  const open = prog(f, 0, 16, easeInOut);
  const [x0, y0] = map(A1.x, A1.y);
  const [x1, y1] = map(A1.x + A1.w, A1.y + A1.h);
  const clip = `inset(${y0 * (1 - open)}px ${(1920 - x1) * (1 - open)}px ${(1080 - y1) * (1 - open)}px ${x0 * (1 - open)}px round ${12 * (1 - open)}px)`;
  const icon = usePop(8, 12);
  const out = prog(f, 80, 90, easeInOut);
  const ring = prog(f, 10, 40);
  return (
    <AbsoluteFill style={{ clipPath: clip, background: C.cream }}>
      <AbsoluteFill style={{ opacity: 1 - out, transform: `scale(${1 + out * 0.04})` }}>
        <Crosshair x={960} y={380} size={140 * ring + 1} color={C.signal} opacity={0.35 * (1 - ring * 0.6)} />
        <div style={{ position: "absolute", left: 0, right: 0, top: 250, display: "flex", justifyContent: "center" }}>
          <Img src={staticFile("app-icon.png")} style={{ width: 230, height: 230, transform: `scale(${icon})`, filter: "drop-shadow(0 24px 40px rgba(49,37,24,0.25))" }} />
        </div>
        <div style={{ position: "absolute", left: 0, right: 0, top: 520, textAlign: "center" }}>
          <Reveal at={16}><div style={{ fontFamily: EN, fontWeight: 700, fontSize: 120, color: C.ink, letterSpacing: -3 }}>PatchLens</div></Reveal>
          <Reveal at={28}><div style={{ fontFamily: JP, fontWeight: 600, fontSize: 38, color: C.mutedDark, marginTop: 18 }}>
            UI修正の意図を、コーディングエージェント向けに構造化する macOS アプリ
          </div></Reveal>
        </div>
      </AbsoluteFill>
      <Grain opacity={0.04} />
    </AbsoluteFill>
  );
};
