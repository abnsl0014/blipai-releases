#!/usr/bin/env python3
"""The language settings in the app's config.json, for the release tests.

settings.py CONFIG show     "auto en,es done shown=1": dictation language, favorites ("-" for
                            none), whether the "Which languages do you speak?" card was
                            answered, how often it was shown
settings.py CONFIG forget   only with the app closed: as if the card had never been shown, and
                            English on its own, as before the test picked anything
"""
import json, sys

path, what = sys.argv[1:3]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
picker = cfg.get("languagePicker") or {}
if what == "show":
    print(cfg.get("dictationLanguage") or "en", ",".join(cfg.get("favoriteLanguages") or []) or "-",
          "done" if picker.get("done") else "open", f"shown={picker.get('shows', 0)}")
elif what == "forget":
    cfg.pop("languagePicker", None)
    cfg["dictationLanguage"] = "en"
    cfg["favoriteLanguages"] = []
    with open(path, "w", encoding="utf-8") as f:
        json.dump(cfg, f)
