import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { C, JP } from "./theme";
import { AnnoRect, Grain, Reveal, Shot, easeInOut, easeOut, prog, usePop } from "./kit";

// Hook (0-72) + turn (72-165): within 2.5 s the vague "fix this" scribble snaps into a precise, ID'd instruction.
export const SHOT_W = 1240;
export const SHOT_X = (1920 - SHOT_W) / 2;
export const SHOT_Y = 250;
export const A1 = { x: 856, y: 460, w: 408, h: 56 };
export const SNAP = 72;
export const OPENING_END = 165;
/** Final transform of the shot at the end of the opening; Brand opens from the A1 rect using it. */
export const shotTransform = (f: number) => {
  const zoom = interpolate(f, [0, SNAP], [1, 1.04], { extrapolateRight: "clamp" }) * interpolate(prog(f, SNAP, SNAP + 22, easeInOut), [0, 1], [1, 0.84]);
  const drop = prog(f, SNAP, SNAP + 22, easeInOut) * 70;
  return { zoom, drop };
};

const Question: React.FC<{ at: number; out: number; x: number; y: number; text: string }> = ({ at, out, x, y, text }) => {
  const f = useCurrentFrame();
  const p = usePop(at, 11);
  const q = prog(f, out, out + 8, easeInOut);
  if (f < at) return null;
  return (
    <div style={{ position: "absolute", left: x, top: y, transform: `scale(${p * (1 - q * 0.3)})`, opacity: 1 - q, transformOrigin: "left center",
      background: C.scribble, color: "#fff", fontFamily: JP, fontWeight: 800, fontSize: 34, padding: "10px 22px", borderRadius: 999,
      boxShadow: "0 10px 30px rgba(229,72,77,0.35)", whiteSpace: "nowrap" }}>{text}</div>
  );
};

export const Opening: React.FC = () => {
  const f = useCurrentFrame();
  const s = SHOT_W / 1440;
  const settle = prog(f, 12, 26, easeInOut);
  const quoteScale = interpolate(f, [0, 10], [1.12, 1], { extrapolateRight: "clamp", easing: easeOut }) * (1 - settle * 0.42);
  const quoteY = interpolate(settle, [0, 1], [440, 40]);
  const quoteOut = prog(f, SNAP - 4, SNAP + 6, easeInOut);
  const shotIn = prog(f, 18, 36);
  const scribble = prog(f, 24, 42, easeInOut);
  const scribbleOut = prog(f, SNAP - 6, SNAP + 4, easeInOut);
  const shake = f >= SNAP - 10 && f < SNAP ? Math.sin(f * 2.3) * 6 : 0;
  const { zoom, drop } = shotTransform(f);
  const cx = (A1.x + A1.w / 2) * s, cy = (A1.y + A1.h / 2 - 8) * s, rx = 290 * s, ry = 70 * s;
  const path = `M ${cx - rx} ${cy + 6} C ${cx - rx} ${cy - ry * 1.2}, ${cx + rx * 1.05} ${cy - ry * 1.3}, ${cx + rx} ${cy - 4}
    S ${cx - rx * 0.4} ${cy + ry * 1.5}, ${cx - rx * 0.95} ${cy - ry * 0.4} L ${cx - rx * 0.7} ${cy - ry * 0.9}`;
  const punch = interpolate(f, [SNAP, SNAP + 3, SNAP + 10], [1, 1.018, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  return (
    <AbsoluteFill style={{ background: C.ink, overflow: "hidden" }}>
      <AbsoluteFill style={{ background: `radial-gradient(1200px 700px at 50% 60%, #2b2b24 0%, ${C.ink} 70%)` }} />
      <div style={{ position: "absolute", left: SHOT_X, top: SHOT_Y, opacity: shotIn, transform: `translateY(${(1 - shotIn) * 60 + drop}px) scale(${zoom * punch}) translateX(${shake}px)`, transformOrigin: "50% 100%" }}>
        <Shot w={SHOT_W} style={{ boxShadow: "0 40px 120px rgba(0,0,0,0.55)" }}>
          {(sc) => (
            <>
              <svg style={{ position: "absolute", inset: 0, opacity: 1 - scribbleOut }} width={SHOT_W} height={900 * sc}>
                <path d={path} fill="none" stroke={C.scribble} strokeWidth={7} strokeLinecap="round" strokeLinejoin="round"
                  pathLength={1} strokeDasharray={1} strokeDashoffset={1 - scribble} />
              </svg>
              <AnnoRect r={A1} s={sc} at={SNAP} color={C.high} id="A1" label="余白 8px → 24px" dur={6} />
            </>
          )}
        </Shot>
      </div>
      <Question at={38} out={SNAP - 6} x={SHOT_X + 1110 * s - 10} y={SHOT_Y + 330 * s} text="どこを？" />
      <Question at={46} out={SNAP - 5} x={SHOT_X + 1140 * s} y={SHOT_Y + 540 * s} text="どれだけ？" />
      <Question at={54} out={SNAP - 4} x={SHOT_X + 240 * s} y={SHOT_Y + 40 * s} text="触ってはいけない場所は？" />
      <div style={{ position: "absolute", left: 0, right: 0, top: quoteY, textAlign: "center", transform: `scale(${quoteScale})`, opacity: 1 - quoteOut }}>
        <div style={{ position: "absolute", left: 0, right: 0, top: -54, fontFamily: JP, fontWeight: 700, fontSize: 30, color: C.signal, letterSpacing: 6, opacity: 1 - settle }}>コーディングエージェントへの UI 修正依頼</div>
        <span style={{ fontFamily: JP, fontWeight: 800, fontSize: 132, color: "#fff", letterSpacing: -2 }}>「ここ、直して。」</span>
      </div>
      <div style={{ position: "absolute", left: 0, right: 0, top: 70, textAlign: "center", fontFamily: JP, fontWeight: 800, color: "#fff", fontSize: 74, lineHeight: 1.25 }}>
        <Reveal at={SNAP + 6}><span>「ここを直して」を、</span></Reveal>
        <Reveal at={SNAP + 14}><span style={{ color: C.signal }}>伝わる実装指示へ。</span></Reveal>
      </div>
      <Grain />
    </AbsoluteFill>
  );
};
