import React from "react";
import { AbsoluteFill, Img, staticFile, useCurrentFrame } from "remotion";
import { C, JP, MONO } from "./theme";
import { Grain, Reveal, Wipe, easeInOut, prog } from "./kit";
import data from "./data/exports.json";

// Outputs (750-990): one annotation dataset → annotated.png / instructions.md / annotations.json,
// all text below is sliced verbatim from the real export in assets/export/.
const mdLines = (() => {
  const L = data.md.split("\n");
  const i = L.findIndex((l) => l.startsWith("### A1"));
  const d = L.findIndex((l) => l.startsWith("## Do not change"));
  return [...L.slice(i, i + 7), "", ...L.slice(d, d + 3)];
})();
const jsonLines = data.json.split("\n").slice(2, 18);

const SYNC = 120;
const CARD_W = 560, CARD_H = 600, TOP = 270;
const XS = [90, 680, 1270];

const Panel: React.FC<{ i: number; at: number; name: string; children: React.ReactNode }> = ({ i, at, name, children }) => {
  const f = useCurrentFrame();
  const p = prog(f, at, at + 20);
  return (
    <div style={{ position: "absolute", left: XS[i], top: TOP, width: CARD_W, height: CARD_H, opacity: p,
      transform: `translateY(${(1 - p) * 80}px) rotate(${(1 - p) * (i - 1) * 3}deg)`, background: C.paper, borderRadius: 20,
      boxShadow: "0 24px 60px rgba(49,37,24,0.16)", overflow: "hidden", border: "1px solid #e3dccf" }}>
      <div style={{ height: 56, background: C.ink, color: "#fff", display: "flex", alignItems: "center", padding: "0 22px", fontFamily: MONO, fontSize: 22, fontWeight: 600, gap: 12 }}>
        <span style={{ width: 12, height: 12, borderRadius: 6, background: C.signal }} />{name}
      </div>
      <div style={{ position: "relative", height: CARD_H - 56, overflow: "hidden" }}>{children}</div>
    </div>
  );
};

const Hi: React.FC<{ x: number; y: number; w: number; h: number; delay?: number; spot?: boolean }> = ({ x, y, w, h, delay = 0, spot }) => {
  const f = useCurrentFrame();
  const p = prog(f, SYNC + delay, SYNC + delay + 14);
  const shade = spot ? `0 0 0 9999px rgba(243,239,231,${0.7 * p})` : "none";
  return <div style={{ position: "absolute", left: x, top: y, width: spot ? w : w * p, height: h, background: spot ? "none" : "rgba(255,91,53,0.16)", border: p > 0 ? `3px solid ${C.signal}` : "none", borderRadius: 8, boxShadow: shade }} />;
};

export const Outputs: React.FC = () => {
  const f = useCurrentFrame();
  const line = prog(f, SYNC + 6, SYNC + 34, easeInOut);
  const focus = prog(f, SYNC, SYNC + 14);
  return (
    <AbsoluteFill><Wipe cx={960} cy={540}>
    <AbsoluteFill style={{ background: C.cream }}>
      <div style={{ position: "absolute", left: 0, right: 0, top: 72, textAlign: "center", fontFamily: JP, fontWeight: 800, fontSize: 62, color: C.ink, height: 90 }}>
        <div style={{ position: "absolute", left: 0, right: 0 }}><Reveal at={0} out={SYNC - 12}>ひとつの注釈データから、<span style={{ color: C.signal }}>3つの成果物</span>。</Reveal></div>
        <div style={{ position: "absolute", left: 0, right: 0 }}><Reveal at={SYNC}>同じ <span style={{ fontFamily: MONO, color: C.signal }}>A1</span> が、画像にもテキストにも。</Reveal></div>
      </div>
      <Panel i={0} at={15} name="annotated.png">
        <Img src={staticFile("annotated-crop.png")} style={{ width: CARD_W, display: "block" }} />
        <Hi x={294} y={218} w={198} h={63} spot />
      </Panel>
      <Panel i={1} at={30} name="instructions.md">
        <div style={{ padding: "18px 22px", fontFamily: MONO, fontSize: 17.5, lineHeight: 1.75, color: C.ink, whiteSpace: "pre-wrap" }}>
          {mdLines.map((l, k) => (
            <div key={k} style={{ fontWeight: l.startsWith("#") ? 700 : 400, color: l.startsWith("#") ? C.ink : "#3f3c36", minHeight: 30, opacity: k === 0 || l.startsWith("Delta") ? 1 : 1 - 0.6 * focus }}>{l}</div>
          ))}
        </div>
        <Hi x={12} y={14} w={536} h={36} delay={4} />
      </Panel>
      <Panel i={2} at={45} name="annotations.json">
        <div style={{ padding: "18px 22px", fontFamily: MONO, fontSize: 18, lineHeight: 1.62, color: "#3f3c36", whiteSpace: "pre" }}>
          {jsonLines.map((l, k) => <div key={k} style={{ overflow: "hidden", textOverflow: "ellipsis", width: 516, opacity: [4, 7, 8, 9].includes(k) ? 1 : 1 - 0.6 * focus }}>{l.replace(/^ {4}/, "")}</div>)}
        </div>
        <Hi x={12} y={14 + 29.2 * 4} w={536} h={34} delay={8} />
      </Panel>
      {/* sync rail across the three outputs */}
      <div style={{ position: "absolute", left: 90, top: TOP + CARD_H + 44, width: (1830 - 90) * line, height: 4, background: C.signal, borderRadius: 2 }} />
      {[0, 1, 2].map((i) => (
        <div key={i} style={{ position: "absolute", left: XS[i] + CARD_W / 2 - 34, top: TOP + CARD_H + 22, opacity: prog(f, SYNC + 10 + i * 6, SYNC + 20 + i * 6),
          background: C.signal, color: "#fff", fontFamily: MONO, fontWeight: 700, fontSize: 26, padding: "6px 14px", borderRadius: 10 }}>A1</div>
      ))}
      <Grain opacity={0.04} />
    </AbsoluteFill>
    </Wipe></AbsoluteFill>
  );
};
