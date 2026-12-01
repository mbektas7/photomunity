import pytest

from app.services.profanity import contains_profanity

BAD = ["siktir git", "S1KT1R", "siiiiktir", "s.i.k.t.i.r", "amk", "AMK ya", "aq", "a q", "amına koyayım", "aminakoyim",
       "orospu çocuğu", "oç", "o ç", "piç", "göt", "götün", "yarrak", "ibne", "pezevenk", "şerefsiz", "kahpe", "yavşak",
       "fuck you", "f u c k", "fuuuck", "motherfucker", "shit", "bullshit", "bitch", "asshole", "cunt", "wtf", "stfu"]
CLEAN = ["sıkıntı yok", "sikinti yok", "götürmek lazım", "ama neden", "amca geldi", "amaç ne", "Amina hanım",
         "I got it", "nice pic", "piknik", "Niger", "Scunthorpe", "Dickens okudum", "class assessment", "sıkı çalış",
         "Sikh tapınağı", "iktidar", "yarar", "kaşık", "İbni Sina", "harika kare!", "Kaçkar gecesi 🌌",
         "pict", "shiitake mantarı", "a b c", "o da gelsin"]


@pytest.mark.parametrize("text", BAD)
def test_detects(text):
    assert contains_profanity(text), text


@pytest.mark.parametrize("text", CLEAN)
def test_clean(text):
    assert not contains_profanity(text), text
