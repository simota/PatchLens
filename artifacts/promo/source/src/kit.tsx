import React from "react";
import { Easing, Img, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from "remotion";
import { C, JP, MONO } from "./theme";

export const easeOut = Easing.bezier(0.16, 1, 0.3, 1);
export const easeInOut = Easing.bezier(0.65, 0, 0.35, 1);

/** 0→1 progress between frames a and b with expo-out easing, clamped. */
export const prog = (f: number, a: number, b: number, ease = easeOut) =>
  interpolate(f, [a, b], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp", easing: ease });

export const usePop = (at: number, damping = 14) => {
  const f = useCurrentFrame();
  const { fps } = useVideoConfig();
  return spring({ frame: f - at, fps, config: { damping, stiffness: 180, mass: 0.7 } });
};

/** Text that rises in with a soft blur, optionally leaving at `out`. */
export const Reveal: React.FC<{ at: number; out?: number; children: React.ReactNode; style?: React.CSSProperties; dy?: number }> = ({ at, out, children, style, dy = 28 }) => {
  const f = useCurrentFrame();
  const p = prog(f, at, at + 18);
  const q = out === undefined ? 0 : prog(f, out, out + 10, easeInOut);
  return (
    <div style={{ opacity: p * (1 - q), transform: `translateY(${(1 - p) * dy - q * 12}px)`, filter: `blur(${(1 - p) * 8 + q * 6}px)`, ...style }}>
      {children}
    </div>
  );
};

/** Source screenshot (1440x900 logical) rendered at width w; children use logical coords via `s`. */
export const Shot: React.FC<{ w: number; src?: string; children?: (s: number) => React.ReactNode; style?: React.CSSProperties; radius?: number }> = ({ w, src = "kumori-signin@2x.png", children, style, radius = 14 }) => {
  const s = w / 1440;
  return (
    <div style={{ position: "relative", width: w, height: 900 * s, borderRadius: radius, ...style }}>
      <Img src={staticFile(src)} style={{ width: w, height: 900 * s, display: "block", borderRadius: radius }} />
      {children?.(s)}
    </div>
  );
};

type R = { x: number; y: number; w: number; h: number };

/** Annotation rectangle that draws its stroke, then shows an ID badge — mirrors the app's canvas language. */
export const AnnoRect: React.FC<{ r: R; s: number; at: number; color: string; id: string; dashed?: boolean; label?: string; fill?: boolean; side?: "left" | "right"; dur?: number }> = ({ r, s, at, color, id, dashed, label, fill = true, side = "left", dur = 14 }) => {
  const f = useCurrentFrame();
  const draw = prog(f, at, at + dur, easeInOut);
  const pop = usePop(at + Math.round(dur / 2));
  const x = r.x * s, y = r.y * s, w = r.w * s, h = r.h * s;
  const per = 2 * (w + h);
  if (f < at) return null;
  return (
    <>
      <svg style={{ position: "absolute", left: x - 4, top: y - 4, overflow: "visible" }} width={w + 8} height={h + 8}>
        <rect x={4} y={4} width={w} height={h} rx={3} fill={fill ? color : "none"} fillOpacity={0.1 * draw}
          stroke={color} strokeWidth={4} strokeDasharray={dashed ? "10 7" : `${per}`} strokeDashoffset={dashed ? 0 : per * (1 - draw)}
          opacity={dashed ? draw : 1} />
      </svg>
      <div style={{ position: "absolute", ...(side === "left" ? { left: x - 8 } : { left: x + w + 10 }), top: side === "left" ? y - 40 : y + h / 2 - 18, transform: `scale(${pop})`, transformOrigin: side === "left" ? "bottom left" : "center left",
        display: "flex", alignItems: "center", gap: 8 }}>
        <div style={{ background: color, color: "#fff", fontFamily: MONO, fontWeight: 700, fontSize: 20, padding: "4px 10px",
          borderRadius: 8, boxShadow: "0 4px 14px rgba(0,0,0,0.25)" }}>{id}</div>
        {label && <div style={{ background: C.ink, color: "#fff", fontFamily: JP, fontWeight: 700, fontSize: 15, padding: "5px 10px", borderRadius: 7, letterSpacing: 1 }}>{label}</div>}
      </div>
    </>
  );
};

export const Grain: React.FC<{ opacity?: number }> = ({ opacity = 0.05 }) => (
  <svg style={{ position: "absolute", inset: 0, width: "100%", height: "100%", opacity, mixBlendMode: "overlay", pointerEvents: "none" }}>
    <filter id="n"><feTurbulence type="fractalNoise" baseFrequency="0.9" numOctaves="2" stitchTiles="stitch" /></filter>
    <rect width="100%" height="100%" filter="url(#n)" />
  </svg>
);

/** Thin crosshair / registration marks: the brand's "targeting" motif. */
export const Crosshair: React.FC<{ x: number; y: number; size?: number; color?: string; opacity?: number }> = ({ x, y, size = 18, color = C.signal, opacity = 1 }) => (
  <svg style={{ position: "absolute", left: x - size, top: y - size, opacity }} width={size * 2} height={size * 2}>
    <line x1={0} y1={size} x2={size * 2} y2={size} stroke={color} strokeWidth={2} />
    <line x1={size} y1={0} x2={size} y2={size * 2} stroke={color} strokeWidth={2} />
  </svg>
);

/** A cursor drags out a rectangle — the Rectangle tool gesture — then hands over to AnnoRect at `end`. */
export const DragRect: React.FC<{ r: R; s: number; at: number; end: number; color: string }> = ({ r, s, at, end, color }) => {
  const f = useCurrentFrame();
  if (f < at - 8 || f > end + 14) return null;
  const appear = prog(f, at - 8, at);
  const d = prog(f, at, end - 4, easeInOut);
  const fade = prog(f, end, end + 12);
  const x = r.x * s, y = r.y * s, w = r.w * s * d, h = r.h * s * d;
  return (
    <>
      {f < end && <div style={{ position: "absolute", left: x, top: y, width: w, height: h, border: `3px dashed ${color}`, background: "rgba(240,122,26,0.08)" }} />}
      <svg style={{ position: "absolute", left: x + w - 4, top: y + h - 2, opacity: appear * (1 - fade), filter: "drop-shadow(0 3px 6px rgba(0,0,0,0.35))" }} width={34} height={44} viewBox="0 0 17 22">
        <path d="M1 1 L1 17 L5 13 L8 20 L11 19 L8 12 L14 12 Z" fill="#111" stroke="#fff" strokeWidth={1.4} strokeLinejoin="round" />
      </svg>
    </>
  );
};

/** Circular reveal used for dark → cream scene changes. */
export const Wipe: React.FC<{ cx: number; cy: number; dur?: number; children: React.ReactNode }> = ({ cx, cy, dur = 16, children }) => {
  const f = useCurrentFrame();
  const r = interpolate(prog(f, 0, dur, easeInOut), [0, 1], [0, 2300]);
  return <div style={{ position: "absolute", inset: 0, clipPath: `circle(${r}px at ${cx}px ${cy}px)` }}>{children}</div>;
};

/** Magnifier showing a region of the source screenshot — mirrors PatchLens ZoomInset (Z1). */
export const Lens: React.FC<{ s: number; at: number; out: number; cx: number; cy: number; lx: number; ly: number; mag: number; r: number; caption: string; color: string; gap?: [number, number] }> = ({ s, at, out, cx, cy, lx, ly, mag, r, caption, color, gap }) => {
  const f = useCurrentFrame();
  const p = usePop(at, 15);
  const q = prog(f, out, out + 10, easeInOut);
  const line = prog(f, at, at + 12);
  if (f < at) return null;
  const k = mag * s; // screen pixels per logical pixel inside the lens
  return (
    <>
      <svg style={{ position: "absolute", inset: 0, overflow: "visible", opacity: 1 - q }} width={1440 * s} height={900 * s}>
        <line x1={cx * s} y1={cy * s} x2={cx * s + (lx - cx * s) * line} y2={cy * s + (ly - cy * s) * line} stroke={color} strokeWidth={3} strokeDasharray="6 5" />
        <circle cx={cx * s} cy={cy * s} r={8} fill={color} />
      </svg>
      <div style={{ position: "absolute", left: lx - r, top: ly - r, width: 2 * r, height: 2 * r, borderRadius: "50%", overflow: "hidden",
        transform: `scale(${p * (1 - q)})`, border: `5px solid ${color}`, boxShadow: "0 20px 50px rgba(0,0,0,0.3)", background: "#fff" }}>
        <Img src={staticFile("kumori-signin@2x.png")} style={{ position: "absolute", width: 1440 * k, height: 900 * k, left: r - cx * k, top: r - cy * k, maxWidth: "none" }} />
        {gap && (() => {
          const y0 = r + (gap[0] - cy) * k, y1 = r + (gap[1] - cy) * k, mid = r + 40;
          return (
            <svg style={{ position: "absolute", inset: 0 }} width={2 * r} height={2 * r}>
              <line x1={0} y1={y0} x2={2 * r} y2={y0} stroke={color} strokeWidth={2} strokeDasharray="5 4" />
              <line x1={0} y1={y1} x2={2 * r} y2={y1} stroke={color} strokeWidth={2} strokeDasharray="5 4" />
              <line x1={mid} y1={y0} x2={mid} y2={y1} stroke={color} strokeWidth={3} />
              <rect x={mid + 8} y={(y0 + y1) / 2 - 15} width={52} height={30} rx={6} fill={color} />
              <text x={mid + 34} y={(y0 + y1) / 2 + 6} textAnchor="middle" fontFamily={MONO} fontWeight={700} fontSize={17} fill="#fff">8px</text>
            </svg>
          );
        })()}
      </div>
      <div style={{ position: "absolute", left: lx - r - 100, top: ly + r + 12, width: 2 * r + 200, textAlign: "center", whiteSpace: "nowrap", opacity: p * (1 - q) }}>
        <span style={{ background: color, color: "#fff", fontFamily: MONO, fontWeight: 700, fontSize: 18, padding: "4px 10px", borderRadius: 7 }}>{caption}</span>
      </div>
    </>
  );
};
