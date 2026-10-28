import React from "react";
import { AbsoluteFill, Composition, Sequence, Audio, staticFile } from "remotion";
import { SourceUI } from "./SourceUI";
import { Opening } from "./Opening";
import { Brand } from "./Brand";
import { Structure } from "./Structure";
import { AppShot } from "./AppShot";
import { Outputs } from "./Outputs";
import { Handoff } from "./Handoff";
import { CTA } from "./CTA";
import TL from "./timeline.json";

const S = TL.scenes as Record<string, number[]>;
// Scenes overlap by a few frames so every cut lands on an already-painted frame (no black flashes).
const seq = (k: string, C: React.FC, tail = 0) => (
  <Sequence key={k} from={S[k][0]} durationInFrames={S[k][1] - S[k][0] + tail}><C /></Sequence>
);

export const Promo: React.FC = () => (
  <AbsoluteFill style={{ background: "#171713" }}>
    {seq("hook", Opening, 103)}
    {seq("brand", Brand)}
    {seq("structure", Structure, 14)}
    {seq("app", AppShot, 18)}
    {seq("outputs", Outputs, 14)}
    {seq("handoff", Handoff, 18)}
    {seq("cta", CTA)}
    <Audio src={staticFile("audio/score.wav")} />
  </AbsoluteFill>
);

export const Root: React.FC = () => (
  <>
    <Composition id="PatchLensPromo" component={Promo} width={1920} height={1080} fps={TL.fps} durationInFrames={TL.duration} />
    <Composition id="SourceUI" component={SourceUI} width={1440} height={900} fps={30} durationInFrames={1} />
  </>
);
