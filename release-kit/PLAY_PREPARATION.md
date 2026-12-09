# CamperBoss — fascicolo Google Play (solo preparazione)

**NON PUBBLICABILE / NESSUN PASS CERTIFICATO.** Fonte: PDF Checklist burocratica Google Play App Factory (09/12/2026), sezioni 1–12. Snapshot sorgente: `riccardopinato/CamperBoss@fe3b10d435e120cc952a90cd6bc06c66b6b2521a`.

## Origine dei dati controllati
pubspec.yaml; android/app/build.gradle.kts; android/app/src/main/AndroidManifest.xml; README.md. Le feature dichiarate sono una classificazione preliminare; analizzare dipendenze native/transitive e merged manifest prima di rispondere a Play Data Safety.

## Rischi e obblighi specifici
- [ ] Gradle aggiornato in questa PR da targetSdk=35 a targetSdk=36 (compileSdk già 36). Prima di Play serve QA Android 16 sul candidate, verifica manifest merged, edge-to-edge e notifiche; **source change ≠ build certificata**.
- [ ] MapLibre e servizi esterni (routing, geocoding e meteo): inventariare coordinate inviate, IP, termini/attribuzioni commerciali, chiavi e caching.
- [ ] Dati veicolo, documenti, OCR e geolocalizzazione: inventario categorie, conservazione, backup, cancellazione e permessi runtime.
- [ ] Il core non richiede account; monetizzazione Pro e Billing rimangono pianificati, non dichiarare IAP/Ads attivi.
- [ ] La distribuzione Android/Web non deve ereditare dichiarazioni iOS attualmente differite.

## Checklist standard applicabile (non spuntata)
- [ ] Confermare package definitivo, stato del progetto, release identity, aggiornamento conservativo e versione/target API 36 o superiore quando richiesto.
- [ ] Confermare tipo account sviluppatore, developer pubblico, trader UE/UK, profilo merchant/fiscalità con titolare e professionista.
- [ ] Controllare tutto l'SDK inventory (inclusi SDK transitivi), manifest merged, permessi, dati locali e rete e classificazione di raccolta/condivisione.
- [ ] Pubblicare privacy policy HTTPS specifica per quest'app, con titolare/contatti verificabili; collegarla nell'app e in Play Console.
- [ ] Completare Data Safety, ads/content rating/target age e dichiarazioni speciali applicabili usando l'esatto AAB.
- [ ] Preparare titolo ≤30 caratteri, breve ≤80, lunga ≤4000, icona 512x512, feature graphic 1024x500 e screenshot reali.
- [ ] Conservare licenze immagini, testi, brand, SDK, contenuti e attribuzioni per uso commerciale.
- [ ] Firmare solo su autorizzazione una build finale AAB; conservare source SHA, versionCode, certificate e SHA256; provare su device fisico.
- [ ] Usare Internal Testing, verificare accessi revisori e closed testing se applicabile all'account; richiedere produzione solo con GO del titolare.
- [ ] Pianificare supporto, cancellazione dati, aggiornamenti periodici, incident response e conservazione evidence.

## Declared capabilities (non certificate)
```json
{
  "accounts": false,
  "ads": false,
  "in_app_purchases": false,
  "cloud_sync": false,
  "foreground_service": false,
  "sensitive_permissions": true
}
```

**Non fare inferenze:** link HTTPS assenti = null; nessun consenso GDPR/Play/Ads acquistato o approvato. Le app a pagamento una tantum non richiedono necessariamente Billing in-app: decidere il modello prima della prima pubblicazione.
