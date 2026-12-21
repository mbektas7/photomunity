import { NextRequest, NextResponse } from "next/server";
import { API_URL, applyTokens, clearTokens, readTokens, refreshTokens, type RefreshResult, type Tokens } from "@/lib/session";

type Ctx = { params: Promise<{ path: string[] }> };

async function handle(req: NextRequest, ctx: Ctx) {
  const { path } = await ctx.params;
  const route = path.join("/");
  const url = `${API_URL}/${path.map(encodeURIComponent).join("/")}${req.nextUrl.search}`;
  const body = req.method === "GET" || req.method === "HEAD" ? undefined : await req.text();

  let { access } = await readTokens();
  const { refresh } = await readTokens();
  let refreshed: Tokens | null = null;

  if (!access && refresh) {
    const r: RefreshResult = await refreshTokens(refresh);
    // Yenileme sunucusu geçici olarak yanıt vermiyorsa oturumu silmek yerine "tekrar dene" de
    if (r === "unavailable") return unavailable();
    if (r !== "invalid") refreshed = r;
    access = refreshed?.access_token;
  }

  const send = (token?: string) =>
    fetch(url, {
      method: req.method,
      headers: {
        "content-type": req.headers.get("content-type") ?? "application/json",
        "accept-language": req.headers.get("accept-language") ?? "tr",
        ...(req.headers.get("x-voter-token") ? { "x-voter-token": req.headers.get("x-voter-token")! } : {}),
        // Gerçek istemci IP'si (Caddy yazar); yoksa tüm web kullanıcıları API'ye tek IP gibi görünür ve hız sınırları ortak işler
        ...(req.headers.get("x-forwarded-for") ? { "x-forwarded-for": req.headers.get("x-forwarded-for")! } : {}),
        ...(token ? { authorization: `Bearer ${token}` } : {}),
      },
      body,
      cache: "no-store",
    });

  let upstream: Response;
  try {
    upstream = await send(access);
  } catch {
    return unavailable();
  }
  let text = upstream.status === 204 ? null : await upstream.text();
  // Yalnızca oturum hatasında yenile; ör. şifre değiştirirken "mevcut şifre yanlış" (401 invalid_credentials) yenileme sebebi değil
  if (upstream.status === 401 && refresh && !refreshed && sessionError(text)) {
    const r: RefreshResult = await refreshTokens(refresh);
    if (r === "unavailable") return unavailable();
    if (r !== "invalid") {
      refreshed = r;
      upstream = await send(r.access_token);
      text = upstream.status === 204 ? null : await upstream.text();
    }
  }

  const res = new NextResponse(text, {
    status: upstream.status,
    headers: { "content-type": upstream.headers.get("content-type") ?? "application/json" },
  });

  if (refreshed) applyTokens(res, refreshed);
  else if (upstream.status === 401 && refresh && sessionError(text)) clearTokens(res);

  if (upstream.ok && text && route === "auth/change-password") {
    // Yeni token çifti yalnızca httpOnly çereze yazılır; tarayıcı JS'ine verilmez
    const fresh = new NextResponse(JSON.stringify({ ok: true }), { status: 200, headers: { "content-type": "application/json" } });
    applyTokens(fresh, JSON.parse(text) as Tokens);
    return fresh;
  }
  if (upstream.ok && route === "auth/account" && req.method === "DELETE") clearTokens(res);
  return res;
}

/** 401 gövdesi oturumla ilgili mi (token yok/geçersiz)? Diğer 401'ler (ör. yanlış şifre) oturumu etkilemez. */
function sessionError(text: string | null) {
  if (!text) return true;
  try {
    const code = JSON.parse(text)?.error?.code;
    return !code || code === "not_authenticated" || code === "invalid_token";
  } catch {
    return true;
  }
}

function unavailable() {
  return NextResponse.json(
    { error: { code: "unavailable", message: "" } },
    { status: 503, headers: { "retry-after": "2" } },
  );
}

export { handle as GET, handle as POST, handle as PUT, handle as PATCH, handle as DELETE };
