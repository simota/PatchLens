import React from "react";
import { AbsoluteFill, Img, staticFile } from "remotion";
import { C, EN, JP, MONO } from "./theme";
import { Grain, Reveal, Wipe, usePop } from "./kit";

// CTA (1065-1200): single intent, same wording as the LP buttons — view the source on GitHub.
export const CTA: React.FC = () => {
  const icon = usePop(2, 13);
  return (
    <Wipe cx={960} cy={760}>
    <AbsoluteFill style={{ background: C.cream }}>
      <div style={{ position: "absolute", left: 0, right: 0, top: 150, display: "flex", justifyContent: "center", alignItems: "center", gap: 28 }}>
        <Img src={staticFile("app-icon.png")} style={{ width: 150, height: 150, transform: `scale(${icon})`, filter: "drop-shadow(0 18px 30px rgba(49,37,24,0.25))" }} />
        <Reveal at={6}><div style={{ fontFamily: EN, fontWeight: 700, fontSize: 96, color: C.ink, letterSpacing: -2.5 }}>PatchLens</div></Reveal>
      </div>
      <div style={{ position: "absolute", left: 0, right: 0, top: 380, textAlign: "center", fontFamily: JP, fontWeight: 800, fontSize: 66, color: C.ink }}>
        <Reveal at={12}>「ここを直して」を、<span style={{ color: C.signal }}>伝わる実装指示へ。</span></Reveal>
      </div>
      <div style={{ position: "absolute", left: 0, right: 0, top: 560, display: "flex", flexDirection: "column", alignItems: "center", gap: 22 }}>
        <Reveal at={24}>
          <div style={{ background: C.ink, color: "#fff", fontFamily: JP, fontWeight: 700, fontSize: 38, padding: "22px 48px", borderRadius: 999, display: "flex", alignItems: "center", gap: 18 }}>
            GitHub でソースを見る<span style={{ color: C.signal, fontSize: 40 }}>↗</span>
          </div>
        </Reveal>
        <Reveal at={30}><div style={{ fontFamily: MONO, fontSize: 36, color: C.ink, fontWeight: 600 }}>github.com/simota/PatchLens</div></Reveal>
        <Reveal at={36}>
          <div style={{ fontFamily: JP, fontSize: 30, color: C.ink, display: "flex", alignItems: "center", gap: 14, marginTop: 6 }}>
            <span style={{ border: `2px solid ${C.ink}`, borderRadius: 999, padding: "4px 16px", fontWeight: 700 }}>一般配布前</span>
            ローカル MVP 実装済み・ソースからビルドして試せます
          </div>
        </Reveal>
      </div>
      <div style={{ position: "absolute", left: 0, right: 0, top: 930, textAlign: "center" }}>
        <Reveal at={42}><div style={{ fontFamily: JP, fontSize: 26, color: C.mutedDark }}>macOS 14 以降 ・ MIT License</div></Reveal>
      </div>
      <Grain opacity={0.04} />
    </AbsoluteFill>
    </Wipe>
  );
};
