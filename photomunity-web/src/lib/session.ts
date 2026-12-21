import "server-only";
import { cookies } from "next/headers";
import type { NextResponse } from "next/server";

export const API_URL = process.env.API_URL ?? "http://localhost:8000/api/v1";

const ACCESS = "fg_at";
const REFRESH = "fg_rt";

export type Tokens = { access_token: string; refresh_token: string; expires_in: number };

export function applyTokens(res: NextResponse, t: Tokens) {
  const base = { httpOnly: true, secure: process.env.NODE_ENV === "production", sameSite: "lax" as const, path: "/" };
  res.cookies.set(ACCESS, t.access_token, { ...base, maxAge: Math.max(t.expires_in - 30, 30) });
  res.cookies.set(REFRESH, t.refresh_token, { ...base, maxAge: 60 * 60 * 24 * 30 });
}

export function clearTokens(res: NextResponse) {
  res.cookies.delete(ACCESS);
  res.cookies.delete(REFRESH);
}

export async function readTokens() {
  const jar = await cookies();
  return { access: jar.get(ACCESS)?.value, refresh: jar.get(REFRESH)?.value };
}

/*
 * Aynı refresh token'ı eş zamanlı istekler ayrı ayrı yenilerse backend bunu "yeniden kullanım"
 * sayıp tüm oturumları kapatır. Bu yüzden yenileme, token başına tek bir istekte birleştirilir.
 * Birden fazla Next.js örneği çalıştırılırsa bu birleştirme Redis'e taşınmalı.
 */
/** "invalid": backend token'ı reddetti (oturum gerçekten bitti). "unavailable": backend'e ulaşılamadı/5xx —
 *  bu durumda çerezler silinmez, kullanıcı geçici bir aksaklık yüzünden oturumdan atılmaz. */
export type RefreshResult = Tokens | "invalid" | "unavailable";

const inflight = new Map<string, Promise<RefreshResult>>();

export function refreshTokens(refreshToken: string): Promise<RefreshResult> {
  let pending = inflight.get(refreshToken);
  if (!pending) {
    pending = fetch(`${API_URL}/auth/refresh`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ refresh_token: refreshToken }),
      cache: "no-store",
    })
      .then(async (r): Promise<RefreshResult> => {
        if (r.ok) return (await r.json()) as Tokens;
        return r.status === 401 ? "invalid" : "unavailable";
      })
      .catch((): RefreshResult => "unavailable");
    inflight.set(refreshToken, pending);
    // Başarılı yenileme 30 sn paylaşılır (eş zamanlı istekler aynı yeni çifti alır); başarısızlık hemen unutulur.
    pending.then((r) => setTimeout(() => inflight.delete(refreshToken), typeof r === "object" ? 30_000 : 0));
  }
  return pending;
}
