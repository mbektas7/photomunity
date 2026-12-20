"""Mesajlarda küfür/hakaret denetimi (TR + EN).

Yaklaşım: metin kelimelere bölünür, her kelime normalleştirilir (küçük harf, Türkçe harfler katlanır, 4→a 0→o 1→i 3→e
@→a $→s 5→s 7→t) ve kelimenin BAŞINDAN eşleşen kalıplarla karşılaştırılır. Böylece "sıkıntı", "götürmek", "ama",
"amca", "Scunthorpe", "Niger" gibi masum kelimeler yakalanmaz. Harfleri boşluk/nokta ile ayırarak yazılan
"s.i.k.t.i.r", "f u c k" gibi biçimler birleştirilerek ayrıca denetlenir; harf tekrarları ("siiiktir") kalıplarda
`+` ile karşılanır.
"""
import re
import unicodedata

_FOLD = str.maketrans({
    "ı": "i", "ş": "s", "ç": "c", "ğ": "g", "ö": "o", "ü": "u", "â": "a", "î": "i", "û": "u",
    "4": "a", "@": "a", "0": "o", "1": "i", "!": "i", "3": "e", "$": "s", "5": "s", "7": "t",
})

# Katlanmış (Türkçe harfsiz) biçimde kelime başından eşleşir. Kalıplar kelimenin tamamına uymalıdır (fullmatch).
_FOLDED = [
    # Türkçe
    r"s+i+k+(t+i+r+.*|t+i+g+.*|e+r+i+m+.*|e+y+i+m+|i+k+.*|i+s+.*|m+e+k+|m+e+|i+m+|i+y+i+m+|e+c+e+.*|e+r+.*|t+i+m+.*)?",
    r"s+k+t+r+.*", r"s+k+e+r+i+m+",
    r"a+m+i+n+a+k+.*", r"a+m+k+", r"a+m+q+", r"a+q+", r"a+m+c+[iı]+k+.*",
    r"o+r+o+s+p+u+.*", r"o+r+s+p+u+.*", r"o+r+o+s+b+u+.*",
    r"y+a+r+a+k+.*", r"d+a+l+y+a+r+a+k+.*",
    r"g+o+t+v+e+r+e+n+.*", r"g+o+t+l+e+k+.*",
    r"p+e+z+e+v+e+n+k+.*", r"k+a+h+p+e+.*", r"y+a+v+s+a+k+.*", r"g+a+v+a+t+.*", r"k+a+l+t+a+k+.*",
    r"i+b+n+e+.*", r"p+u+s+t+.*", r"s+e+r+e+f+s+i+z+.*", r"t+a+s+a+k+.*", r"t+a+s+s+a+k+.*", r"f+a+h+i+s+e+.*",
    r"g+e+r+i+z+e+k+a+l+i+.*", r"g+e+r+i+z+e+k+a+l+[iı]+.*",
    # İngilizce
    r"f+u+c+k+.*", r"f+u+k+(e+r+.*|i+n+g+.*)?", r"f+c+k+.*", r"w+t+f+", r"s+t+f+u+",
    r"s+h+i+t+(s+|t+y+|h+e+a+d+.*|t+e+r+.*)?", r"b+u+l+l+s+h+i+t+.*",
    r"b+i+t+c+h+.*", r"a+s+s+h+o+l+e+.*", r"b+a+s+t+a+r+d+.*", r"c+u+n+t+.*", r"m+o+t+h+e+r+f+.*",
    r"s+l+u+t+(s+|t+y+)?", r"w+h+o+r+e+.*", r"f+a+g+(s+|g+o+t+.*|o+t+.*)?", r"n+i+g+g+(e+r+|a+).*", r"r+e+t+a+r+d+(s+|e+d+)?",
    r"d+i+c+k+h+e+a+d+.*", r"j+e+r+k+o+f+f+.*",
]
# Türkçe harfiyle yazılınca anlamı netleşenler (katlanınca "pic" = picture gibi masum kelimelere çarpar)
# ("göt" katlanınca İngilizce "got" olur; "amına" katlanınca "Amina" adına çarpar)
_RAW = [r"piç+.*", r"oç+", r"göt(ü|ün|ünü|üne|e|ten|oş.*)?", r"amına.*", r"amk+"]

_FOLDED_RE = re.compile("|".join(f"(?:{p})" for p in _FOLDED))
_RAW_RE = re.compile("|".join(f"(?:{p})" for p in _RAW))
_WORD = re.compile(r"[^\W_]+|[@$!]+[^\W_]*", re.UNICODE)
# Tek harflerin ayraçla dizildiği bölümler: "s.i.k", "f u c k", "a-m-k"
_SPACED = re.compile(r"(?<![^\W_])(?:[^\W_][\s.\-_*+]+){1,}[^\W_](?![^\W_])", re.UNICODE)


def _lower(text: str) -> str:
    # Türkçe büyük harfler: İ → i, I → ı
    return unicodedata.normalize("NFC", text.replace("İ", "i").replace("I", "ı")).lower()


def _fold(word: str) -> str:
    return word.translate(_FOLD)


def contains_profanity(text: str | None) -> bool:
    if not text:
        return False
    low = _lower(text)
    words = _WORD.findall(low)
    for m in _SPACED.finditer(low):
        words.append(re.sub(r"[\s.\-_*+]+", "", m.group(0)))
    for w in words:
        if _RAW_RE.fullmatch(w):
            return True
        f = _fold(w)
        if _FOLDED_RE.fullmatch(f):
            return True
    return False


def any_profanity(*texts: str | None) -> bool:
    """Birden çok alanı (başlık, açıklama, etiketler…) tek seferde denetler."""
    return any(contains_profanity(t) for t in texts if t)
