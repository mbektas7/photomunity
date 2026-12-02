/** Yazarken ifadeleri emojiye çevirme: ":D " → "😄 ". Yalnızca tek başına duran ifadeler (metin başı ya da boşluktan sonra). */
const EMOTICONS: Record<string, string> = {
  ":D": "😄",
  ":)": "🙂",
  ":-)": "🙂",
  ":(": "🙁",
  ":-(": "🙁",
  ";)": "😉",
  ":P": "😛",
  ":p": "😛",
  ":O": "😮",
  ":o": "😮",
  ":'(": "😢",
  "<3": "❤️",
  XD: "😆",
  xD: "😆",
  ":*": "😘",
  ":|": "😐",
};

/** `end` konumunda biten ifadeyi (önünde boşluk ya da metin başı varsa) emojiye çevirir. */
function replaceTokenEndingAt(text: string, end: number): { text: string; shift: number } | null {
  let start = end;
  while (start > 0 && !/\s/.test(text[start - 1]!)) start--;
  const token = text.slice(start, end);
  const emoji = Object.prototype.hasOwnProperty.call(EMOTICONS, token) ? EMOTICONS[token]! : null;
  if (!emoji) return null;
  return { text: text.slice(0, start) + emoji + text.slice(end), shift: emoji.length - token.length };
}

/**
 * Yazma alanı değişince çağrılır: az önce tek bir boşluk/satır sonu yazıldıysa ondan önceki ifadeyi çevirir.
 * Yapıştırma ya da silmede dokunmaz. Değişiklik yoksa null; varsa yeni metin ve imleç konumu.
 */
export function emoticonOnType(prev: string, next: string, caret: number): { text: string; caret: number } | null {
  if (next.length !== prev.length + 1 || caret < 2) return null;
  const typed = next[caret - 1];
  if (!typed || !/\s/.test(typed)) return null;
  // Yalnızca imleçteki tek karakter eklendiyse (başka yerde değişiklik yok)
  if (next.slice(0, caret - 1) + next.slice(caret) !== prev) return null;
  const r = replaceTokenEndingAt(next, caret - 1);
  return r ? { text: r.text, caret: caret + r.shift } : null;
}

/** Gönderirken: metnin sonundaki (henüz boşlukla bitmemiş) ifadeyi çevirir. */
export function emoticonOnSend(text: string): string {
  return replaceTokenEndingAt(text, text.length)?.text ?? text;
}
