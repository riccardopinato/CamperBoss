# Release Kit v1 — CamperBoss

Sorgente `fe3b10d435e120cc952a90cd6bc06c66b6b2521a`. Canonical validator: [App-Factory-Core@24971bfc4913d4d9be399c138185fb089e30c970](https://github.com/riccardopinato/App-Factory-Core/tree/24971bfc4913d4d9be399c138185fb089e30c970/release-kit/v1). Solo inventario e check strutturale, **mai certificazione Play**.

- `manifest.json`: 14 gate, con NOT_VERIFIED per i gate applicabili e NOT_APPLICABLE soltanto quando il flag dichiarato è falso.
- [PLAY_PREPARATION.md](PLAY_PREPARATION.md): attività tratte dalla checklist PDF, specificità dell'app e prove mancanti.
- CI `Factory Play paperwork preflight`: schema/contratto Core pinned; nessun segreto, firmatura, build APK/AAB, invio Store, Ads o Billing.
- Prima di ogni release: rieseguire l'audit sull'AAB esatto, confrontare con l'app reale e registrare URL/evidenze per ciascun gate.
