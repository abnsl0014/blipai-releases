#!/usr/bin/env python3
"""score.py CODE TEXT: how much of that clip's sentence is in TEXT, in percent.

Words, case and punctuation ignored; characters for Chinese and Japanese, which write no
spaces. TEXT written in another alphabet or another language scores near 0, so this also
says whether the words came out in the language that was spoken. TEXT can be @FILE (UTF-8).
"""
import json, os, re, sys, unicodedata

def units(text, by_character):
    text = unicodedata.normalize("NFC", text).lower()
    # Letters with their vowel signs (Hindi's are "marks", which \\w leaves out) and digits.
    clean = "".join(c if unicodedata.category(c)[0] in "LMN" else " " for c in text)
    return [c for c in clean if c != " "] if by_character else clean.split()

def score(code, text):
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "clips.json"), encoding="utf-8") as f:
        clip = next(c for c in json.load(f)["clips"] if c["code"] == code)
    by_character = code in ("ja", "zh-CN")
    want, have = units(clip["text"], by_character), set(units(text, by_character))
    return round(100 * sum(u in have for u in want) / len(want))

if __name__ == "__main__":
    text = sys.argv[2]
    if text.startswith("@"):
        with open(text[1:], encoding="utf-8-sig", errors="replace") as f:
            text = f.read()
    print(score(sys.argv[1], text))
