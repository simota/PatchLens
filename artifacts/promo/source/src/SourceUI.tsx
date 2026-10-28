import React from "react";
import { AbsoluteFill } from "remotion";

// Synthetic, fictional sign-in screen ("Kumori") used as the PatchLens source screenshot.
// Layout uses absolute coordinates (1440x900 logical) so annotation rects can be exact.
const JP = '"Hiragino Sans", "Hiragino Kaku Gothic ProN", sans-serif';
const blue = "#3E63DD";

const abs = (x: number, y: number, w: number, h: number): React.CSSProperties => ({
  position: "absolute", left: x, top: y, width: w, height: h,
});

const Input: React.FC<{ y: number; label: string; value: string; dots?: boolean }> = ({ y, label, value, dots }) => (
  <>
    <div style={{ ...abs(860, y - 26, 400, 20), fontSize: 14, fontWeight: 600, color: "#30343F" }}>{label}</div>
    <div style={{ ...abs(860, y, 400, 48), border: "1px solid #D5D8E0", borderRadius: 4, background: "#FBFBFD",
      display: "flex", alignItems: "center", paddingLeft: 16, boxSizing: "border-box", fontSize: 15,
      color: dots ? "#30343F" : "#9097A6", letterSpacing: dots ? 3 : 0 }}>{value}</div>
  </>
);

export const SourceUI: React.FC = () => (
  <AbsoluteFill style={{ background: "#F4F5F8", fontFamily: JP, color: "#1B1E27" }}>
    {/* left brand panel */}
    <div style={{ ...abs(0, 0, 760, 900), background: "linear-gradient(160deg, #EEF1FB 0%, #F7F4FB 100%)" }} />
    <div style={{ ...abs(64, 48, 150, 40), display: "flex", alignItems: "center", gap: 10 }}>
      <svg width="36" height="36" viewBox="0 0 36 36"><circle cx="13" cy="20" r="10" fill={blue} /><circle cx="23" cy="15" r="11" fill="#7C8FF0" opacity={0.85} /></svg>
      <span style={{ fontSize: 22, fontWeight: 700, letterSpacing: -0.3 }}>Kumori</span>
    </div>
    <div style={{ ...abs(64, 250, 620, 140), fontSize: 44, fontWeight: 700, lineHeight: 1.35, letterSpacing: -0.5 }}>
      チームのメモを、<br />ひとつの場所に。
    </div>
    <div style={{ ...abs(64, 400, 560, 60), fontSize: 17, color: "#5A6070", lineHeight: 1.7 }}>
      議事録もアイデアも、検索ひとつで見つかるワークスペース。
    </div>
    {/* illustration: stacked note cards */}
    {[0, 1, 2].map((i) => (
      <div key={i} style={{ ...abs(96 + i * 150, 520 + (i % 2) * 30, 180, 200), background: "#fff", borderRadius: 14,
        boxShadow: "0 12px 30px rgba(40,50,90,0.10)", padding: 18, boxSizing: "border-box" }}>
        <div style={{ width: 70, height: 10, borderRadius: 5, background: ["#3E63DD", "#E5484D", "#30A46C"][i], opacity: 0.85 }} />
        {[0, 1, 2, 3].map((j) => (
          <div key={j} style={{ marginTop: 16, height: 8, borderRadius: 4, background: "#E6E8EF", width: `${90 - j * 15}%` }} />
        ))}
      </div>
    ))}
    <div style={{ ...abs(64, 838, 620, 24), fontSize: 13, color: "#6B7180" }}>
      © 2026 Kumori Inc.　利用規約　プライバシーポリシー
    </div>

    {/* sign-in card */}
    <div style={{ ...abs(820, 130, 480, 640), background: "#fff", borderRadius: 16, boxShadow: "0 20px 50px rgba(30,40,80,0.10)" }} />
    <div style={{ ...abs(860, 170, 400, 40), fontSize: 28, fontWeight: 700 }}>サインイン</div>
    <div style={{ ...abs(860, 214, 400, 22), fontSize: 14, color: "#6B7180" }}>Kumori アカウントでログイン</div>
    <Input y={284} label="メールアドレス" value="you@example.com" />
    <Input y={376} label="パスワード" value="●●●●●●●●●●" dots />
    <div style={{ ...abs(860, 436, 400, 20), fontSize: 13, color: "#6B7180" }}>アカウントにサインインして続行します。</div>
    <div style={{ ...abs(860, 464, 400, 48), background: "#59627A", borderRadius: 4, color: "#fff",
      display: "flex", alignItems: "center", justifyContent: "center", fontSize: 16, fontWeight: 600 }}>サインイン</div>
    <div style={{ ...abs(860, 540, 400, 20), display: "flex", alignItems: "center", gap: 12, fontSize: 13, color: "#8A90A0" }}>
      <div style={{ flex: 1, height: 1, background: "#E3E5EB" }} />または<div style={{ flex: 1, height: 1, background: "#E3E5EB" }} />
    </div>
    <div style={{ ...abs(860, 576, 400, 48), border: "1px solid #D5D8E0", borderRadius: 4, display: "flex",
      alignItems: "center", justifyContent: "center", fontSize: 15, fontWeight: 600, color: "#30343F" }}>Google で続行</div>
    <div style={{ ...abs(860, 660, 400, 22), fontSize: 14, color: "#6B7180", textAlign: "center" }}>
      アカウントをお持ちでない方は <span style={{ color: blue, fontWeight: 600 }}>新規登録</span>
    </div>
  </AbsoluteFill>
);
