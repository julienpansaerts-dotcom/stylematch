#!/usr/bin/env python3
"""Affiche les derniers rapports de plantage envoyés depuis TestFlight
(« Envoyer un retour » après un plantage), via l'API App Store Connect.

Variables : ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUNDLE_ID, CRASH_LIMIT (défaut 3).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT

API = "https://api.appstoreconnect.apple.com/v1"


def token() -> str:
    with open(os.environ["ASC_KEY_PATH"], encoding="utf-8") as handle:
        key = handle.read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


def get(path: str, bearer: str, params: dict | None = None) -> dict:
    url = f"{API}/{path}" + (f"?{urllib.parse.urlencode(params)}" if params else "")
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {bearer}"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"::error::App Store Connect {error.code} sur {path} : {error.read().decode()[:800]}")


def main() -> None:
    bearer = token()
    limit = int(os.environ.get("CRASH_LIMIT", "3"))
    apps = get("apps", bearer, {"filter[bundleId]": os.environ["BUNDLE_ID"]}).get("data", [])
    if not apps:
        sys.exit("::error::App introuvable.")
    app_id = apps[0]["id"]

    crashes = get(f"apps/{app_id}/betaFeedbackCrashSubmissions", bearer,
                  {"limit": limit, "sort": "-createdDate"}).get("data", [])
    if not crashes:
        print("::warning::Aucun rapport de plantage reçu. Après le plantage, choisis « Partager » "
              "dans la fenêtre TestFlight qui propose d'envoyer un retour, puis relance ce workflow.")
        return

    for crash in crashes:
        attrs = crash.get("attributes", {})
        print("=" * 80)
        build = get(f"betaFeedbackCrashSubmissions/{crash['id']}/build", bearer).get("data") or {}
        version = build.get("attributes", {}).get("version", "?")
        print(f"Plantage du {attrs.get('createdDate')} · build {version} "
              f"· {attrs.get('deviceModel')} iOS {attrs.get('osVersion')}")
        if attrs.get("comment"):
            print(f"Commentaire : {attrs['comment']}")
        log = get(f"betaFeedbackCrashSubmissions/{crash['id']}/crashLog", bearer)
        text = (log.get("data") or {}).get("attributes", {}).get("logText", "")
        print(text or "(rapport vide)")


if __name__ == "__main__":
    main()
