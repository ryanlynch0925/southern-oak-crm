// Migrations 025 and 028 issue 32 random bytes encoded as lowercase hex.
export const reviewPath = `${import.meta.env.BASE_URL}estimate/review/`;

export function reviewToken({ pathname, hash }: Location): string | null {
  if (pathname !== reviewPath.slice(0, -1) && !pathname.startsWith(reviewPath)) return null;
  // Hosts with an SPA rewrite can reach this code directly with an old path link.
  const token = pathname.slice(reviewPath.length) || hash.slice(1);
  return /^[0-9a-f]{64}$/.test(token) ? token : "";
}
