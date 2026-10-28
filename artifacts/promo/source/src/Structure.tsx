import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { C, JP, MONO } from "./theme";
import { AnnoRect, DragRect, Grain, Lens, Reveal, Shot, easeInOut, prog } from "./kit";

// Structure (255-615): annotations become ID'd structured records, including DO NOT CHANGE.
const W = 1060;
const R = {
  A1: { x: 856, y: 460, w: 408, h: 56 },
  A2: { x: 856, y: 432, w: 408, h: 22 },
  A3: { x: 856, y: 566, w: 408, h: 62 },
  A4: { x: 56, y: 40, w: 176, h: 56 },
  A5: { x: 56, y: 828, w: 560, h: 40 },
};
const DRAG = 20;
const T = { A1: 45, A2: 105, A3: 165, A4: 255, A5: 285 };

const Card: React.FC<{ at: number; id: string; color: string; kind: string; children: React.ReactNode; dnc?: boolean }> = ({ at, id, color, kind, children, dnc }) => {
  const f = useCurrentFrame();
  const p = prog(f, at + 6, at + 24);
  if (f < at + 6) return <div style={{ height: 0 }} />;
  return (
    <div style={{ opacity: p, transform: `translateX(${(1 - p) * 60}px)`, background: dnc ? "#f4effe" : C.paper,
      border: `2px ${dnc ? "dashed" : "solid"} ${dnc ? C.dnc : "#e3dccf"}`, borderRadius: 16, padding: "16px 22px", marginBottom: 14,
      boxShadow: "0 10px 30px rgba(49,37,24,0.08)", display: "flex", gap: 18, alignItems: "flex-start" }}>
      <div style={{ background: color, color: "#fff", fontFamily: MONO, fontWeight: 700, fontSize: 24, padding: "6px 12px", borderRadius: 9 }}>{id}</div>
      <div style={{ flex: 1 }}>
        <div style={{ fontFamily: MONO, fontSize: 18, color: dnc ? C.dnc : C.muted, fontWeight: 700, letterSpacing: 1, marginBottom: 6 }}>{kind}</div>
        <div style={{ fontFamily: JP, fontSize: 25, color: C.ink, fontWeight: 600, lineHeight: 1.45 }}>{children}</div>
      </div>
    </div>
  );
};

const Delta: React.FC<{ at: number; from: number; to: number; unit: string; prop: string }> = ({ at, from, to, unit, prop }) => {
  const f = useCurrentFrame();
  const pop = interpolate(prog(f, at + 16, at + 30), [0, 0.5, 1], [1, 1.35, 1]);
  return (
    <span style={{ fontFamily: MONO, fontSize: 23, background: C.ink, color: "#fff", borderRadius: 8, padding: "3px 10px", marginTop: 6, display: "inline-block" }}>
      {prop} {from}{unit} → <span style={{ color: C.signal, display: "inline-block", transform: `scale(${pop})` }}>{to}{unit}</span>
    </span>
  );
};

export const Structure: React.FC = () => {
  const f = useCurrentFrame();
  const enter = prog(f, 0, 22);
  const cam = interpolate(f, [0, 360], [1, 1.035]);
    return (
    <AbsoluteFill style={{ background: C.cream }}>
      <div style={{ position: "absolute", left: 80, top: 64, fontFamily: JP, fontWeight: 800, fontSize: 60, color: C.ink, letterSpacing: -1 }}>
        <div style={{ position: "relative", height: 84 }}>
          <div style={{ position: "absolute", whiteSpace: "nowrap" }}><Reveal at={4} out={T.A4 - 20}>注釈は、<span style={{ color: C.signal }}>IDつきの構造化データ</span>に。</Reveal></div>
          <div style={{ position: "absolute", whiteSpace: "nowrap" }}><Reveal at={T.A4 - 10}>変えない場所も、<span style={{ color: C.dnc }}>指示の一部</span>に。</Reveal></div>
        </div>
      </div>
      <div style={{ position: "absolute", left: 80, top: 230, transform: `translateY(${(1 - enter) * 40}px) scale(${cam})`, opacity: enter, transformOrigin: "0% 50%" }}>
        <Shot w={W} style={{ boxShadow: "0 30px 80px rgba(49,37,24,0.22)" }}>
          {(s) => (
            <>
                            <DragRect r={R.A1} s={s} at={DRAG} end={T.A1} color={C.high} />
              <AnnoRect r={R.A2} s={s} at={T.A2} color={C.medium} id="A2" side="right" />
              <AnnoRect r={R.A1} s={s} at={T.A1} color={C.high} id="A1" />
              <AnnoRect r={R.A3} s={s} at={T.A3} color={C.medium} id="A3" />
              <Lens s={s} at={T.A1 + 22} out={T.A3 - 6} cx={1000} cy={459} lx={370} ly={500} mag={6} r={130} caption="Z1 拡大表示（現在の状態）" color={C.high} gap={[456, 464]} />
              <AnnoRect r={R.A4} s={s} at={T.A4} color={C.dnc} id="A4" dashed label="DO NOT CHANGE" />
              <AnnoRect r={R.A5} s={s} at={T.A5} color={C.dnc} id="A5" dashed label="DO NOT CHANGE" />
            </>
          )}
        </Shot>
      </div>
      <div style={{ position: "absolute", left: 1200, top: 210, width: 650 }}>
        <Card at={T.A1} id="A1" color={C.high} kind="SPACING · HIGH">
          サインインボタン上の余白<br /><Delta at={T.A1} from={8} to={24} unit="px" prop="margin-top" />
        </Card>
        <Card at={T.A2} id="A2" color={C.medium} kind="COPY · MEDIUM">
          <span style={{ color: C.muted, textDecoration: "line-through", fontSize: 21 }}>アカウントにサインインして続行します。</span><br />
          <span style={{ fontSize: 23, letterSpacing: -0.3 }}>メールアドレスとパスワードを入力してください。</span>
        </Card>
        <Card at={T.A3} id="A3" color={C.medium} kind="STYLE · MEDIUM">
          「Google で続行」の角丸 <span style={{ fontFamily: MONO }}>4px → 12px</span>
        </Card>
        <Card at={T.A4} id="A4" color={C.dnc} kind="DO NOT CHANGE · brand-lock" dnc>ロゴの形・配色・余白</Card>
        <Card at={T.A5} id="A5" color={C.dnc} kind="DO NOT CHANGE · legal-lock" dnc>フッターの法務文言</Card>
      </div>
      <Grain opacity={0.04} />
    </AbsoluteFill>
  );
};
