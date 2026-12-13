# Neue Werkspresets (Punkt 5, W4) — Rezepte

Diese Rezepte werden zu den neuen Werkspresets gebaut, sobald die Apple-Klänge aufgenommen sind
(Owner-Protokoll 20.11. Punkt 6, Preset „Klang Apple Grundstock“). Bis dahin prüft ein Test nur ihre
Struktur; gebaut und angehört wird erst mit den echten Klängen — kein Ersatzklang.

Klang-Aliase (aus „Klang Apple Grundstock“ per `kit import-preset`):

| Alias | Kanalzug | Slot |
|---|---|---|
| `apple.dls.piano` | Piano | instrument |
| `apple.dls.rhodes` | Rhodes | instrument |
| `apple.dls.strings` | Strings | instrument |
| `apple.dls.pad` | Pad | instrument |
| `apple.dls.bass` | Bass | instrument |
| `apple.reverb` | Piano | 1 |
| `apple.delay` | Piano | 2 |

Filterfahrten über Apple-Effektparameter folgen erst, wenn deren Parameteradressen am Gerät gemessen sind (V0).
