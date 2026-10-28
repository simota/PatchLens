import React from "react";
import { AbsoluteFill, useCurrentFrame } from "remotion";
import { C, JP, MONO } from "./theme";
import { Grain, Reveal, prog } from "./kit";

// Handoff (990-1065): the three files go into an agent prompt. No claim about agent output.
const FILES = ["annotated.png", "instructions.md", "annotations.json"];
const PROMPT = "instructions.md の A1〜A3 を実装して。A4・A5 は変更しないこと。";
const MODES = ["単一画像", "before / after", "複数 variant", "Mac 上でローカル処理"];

export const Handoff: React.FC = () => {
  const f = useCurrentFrame();
  const typed = Math.floor(PROMPT.length * prog(f, 14, 38, (t) => t));
  return (
    <AbsoluteFill style={{ background: C.ink, opacity: prog(f, 0, 8) }}>
      <div style={{ position: "absolute", left: 0, right: 0, top: 120, textAlign: "center", fontFamily: JP, fontWeight: 800, fontSize: 62, color: "#fff" }}>
        <Reveal at={8}>コーディングエージェントへ、<span style={{ color: C.signal }}>そのまま渡せる。</span></Reveal>
      </div>
      <div style={{ position: "absolute", left: 360, top: 330, width: 1200, background: C.ink2, border: `1px solid ${C.line}`, borderRadius: 20, padding: "30px 36px", boxShadow: "0 30px 90px rgba(0,0,0,0.5)" }}>
        <div style={{ display: "flex", gap: 14, marginBottom: 26 }}>
          {FILES.map((n, i) => {
            const p = prog(f, 6 + i * 5, 20 + i * 5);
            return (
              <div key={n} style={{ opacity: p, transform: `translateX(${(1 - p) * -80}px)`, fontFamily: MONO, fontSize: 24, color: "#fff",
                background: "#2f302a", border: `1px solid ${C.line}`, borderRadius: 10, padding: "8px 16px" }}>
                <span style={{ color: C.signal }}>@</span>{n}
              </div>
            );
          })}
        </div>
        <div style={{ fontFamily: JP, fontSize: 31, color: "#eae6dc", minHeight: 52, whiteSpace: "nowrap" }}>
          <span style={{ color: C.signal, fontFamily: MONO }}>&gt; </span>{PROMPT.slice(0, typed)}
          <span style={{ opacity: Math.floor(f / 8) % 2 ? 1 : 0, color: C.signal }}>▍</span>
        </div>
      </div>
      <div style={{ position: "absolute", left: 0, right: 0, top: 640, display: "flex", justifyContent: "center", gap: 18 }}>
        {MODES.map((m, i) => (
          <Reveal key={m} at={30 + i * 4}>
            <div style={{ fontFamily: JP, fontSize: 28, color: "#d8d3c8", border: `1px solid ${C.line}`, borderRadius: 999, padding: "10px 26px" }}>{m}</div>
          </Reveal>
        ))}
      </div>
      <Grain />
    </AbsoluteFill>
  );
};
