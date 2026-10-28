import React from "react";
import { AbsoluteFill, Img, interpolate, staticFile, useCurrentFrame } from "remotion";
import { C, JP } from "./theme";
import { Grain, Reveal, easeInOut, prog } from "./kit";

// Real app (615-750): the actual PatchLens editor captured from a Debug build.
// Rings are a video overlay pointing at what is already on screen (canvas A1 ↔ Changes row A1).
const IMG_W = 1360;
// measured in displayed-image pixels (app-editor.png scaled to 1360 wide)
const CANVAS_A1 = { x: 662, y: 470, w: 313, h: 72 };
const ROW_A1 = { x: 1085, y: 488, w: 265, h: 68 };
const FOCUS = { x: 1000, y: 512 };

const Ring: React.FC<{ r: { x: number; y: number; w: number; h: number }; at: number }> = ({ r, at }) => {
  const f = useCurrentFrame();
  const p = prog(f, at, at + 12);
  return <div style={{ position: "absolute", left: r.x - 6 * p, top: r.y - 6 * p, width: r.w + 12 * p, height: r.h + 12 * p, opacity: p,
    border: `4px solid ${C.signal}`, borderRadius: 12, boxShadow: `0 0 0 9999px rgba(10,10,8,${0.12 * p})` }} />;
};

export const AppShot: React.FC = () => {
  const f = useCurrentFrame();
  const enter = prog(f, 0, 24);
  const push = prog(f, 30, 70, easeInOut);
  const scale = interpolate(enter, [0, 1], [0.92, 1]) * interpolate(push, [0, 1], [1, 1.22]);
  // move FOCUS (image coords, container-relative at left 280 / top 20) to the clip area's centre (960, 435)
  const tx = interpolate(push, [0, 1], [0, 960 - (280 + FOCUS.x)]);
  const ty = interpolate(push, [0, 1], [0, 435 - (20 + FOCUS.y)]);
  const link = prog(f, 78, 92, easeInOut);
  return (
    <AbsoluteFill style={{ background: C.ink, opacity: prog(f, 0, 12, easeInOut) }}>
      <AbsoluteFill style={{ background: `radial-gradient(1000px 600px at 50% 70%, #2d2c25 0%, ${C.ink} 75%)` }} />
      <div style={{ position: "absolute", left: 0, right: 0, top: 56, textAlign: "center", fontFamily: JP, zIndex: 2, opacity: 1 - prog(f, 124, 134) }}>
        <Reveal at={6}><div style={{ fontSize: 24, color: C.signal, fontWeight: 700, letterSpacing: 4 }}>実際の PatchLens エディタ</div></Reveal>
        <Reveal at={12}><div style={{ fontSize: 54, color: "#fff", fontWeight: 800, marginTop: 10 }}>キャンバスの注釈が、そのまま変更リストに。</div></Reveal>
      </div>
      <div style={{ position: "absolute", left: 0, top: 210, width: 1920, height: 870, overflow: "hidden" }}>
        <div style={{ position: "absolute", left: 280, top: 20, width: IMG_W, transform: `translate(${tx}px, ${ty}px) scale(${scale})`,
          transformOrigin: `${FOCUS.x}px ${FOCUS.y}px`, opacity: enter }}>
          <Img src={staticFile("app-editor.png")} style={{ width: IMG_W, display: "block", borderRadius: 22, boxShadow: "0 50px 140px rgba(0,0,0,0.6)" }} />
          <div style={{ position: "absolute", inset: 0, borderRadius: 22, overflow: "hidden" }}>
            {f >= 66 && <Ring r={CANVAS_A1} at={66} />}
            {f >= 74 && <Ring r={ROW_A1} at={74} />}
          </div>
          <svg style={{ position: "absolute", left: 0, top: 0, overflow: "visible" }} width={IMG_W} height={850}>
            <line x1={CANVAS_A1.x + CANVAS_A1.w + 6} y1={CANVAS_A1.y + CANVAS_A1.h / 2} x2={CANVAS_A1.x + CANVAS_A1.w + 6 + (ROW_A1.x - 6 - CANVAS_A1.x - CANVAS_A1.w - 6) * link}
              y2={CANVAS_A1.y + CANVAS_A1.h / 2 + (ROW_A1.y + ROW_A1.h / 2 - CANVAS_A1.y - CANVAS_A1.h / 2) * link} stroke={C.signal} strokeWidth={3} />
          </svg>
        </div>
      </div>
      <Grain />
    </AbsoluteFill>
  );
};
