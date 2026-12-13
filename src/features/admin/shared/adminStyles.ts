import type { CSSProperties } from "react";

export const B = {
  dark: "#16130D",
  dark2: "#121A10",
  mid: "#16130D",
  gray: "#66705F",
  lgray: "#98A18F",
  border: "#D8D2C3",
  sand: "#FAFAF7",
  sandD: "#F5F6F2",
  tan: "#D4B47D",
  bronze: "#9A741A",
  bronzeL: "#B98A2E",
  green: "#172315",
  green2: "#25301E",
  white: "#FFFFFF",
};

export const INP = {
  width: "100%",
  padding: "9px 12px",
  border: `1px solid ${B.border}`,
  borderRadius: 6,
  fontSize: ".88rem",
  fontFamily: "inherit",
  background: B.white,
  color: B.dark,
  outline: "none",
  boxSizing: "border-box",
} satisfies CSSProperties;

export const labelStyle = { display: "block", fontSize: ".76rem", fontWeight: 700, color: B.dark, marginBottom: 4 };
