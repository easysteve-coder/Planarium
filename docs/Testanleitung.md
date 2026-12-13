# Testanleitung – Planarium

Stand: 20.11.2026, Bundle 1118 (`2aa280c`); T13.7 ff. (Senden an Dienste) ab Bundle 1119 (`f1da8e9`), T13.12 ff. (Abo) ab dem Bundle danach. Die Bedienung selbst steht in
[`Anleitung.md`](Anleitung.md); die Abschnittsnummern „(A 4.1)“ verweisen dorthin.

Diese Anleitung prüft die App so, wie du sie benutzt: am echten Scanner, mit echten Plug-ins, mit Controller und
MIDI-Geräten. Sie ersetzt nicht die automatischen Tests, sondern prüft das, was sie nicht sehen können: Gerät, Klang,
Hände, Bühne.

## Regeln für jeden Test

1. **Sicherheit zuerst:** Hängt ein Ton oder klingt etwas falsch laut: **PANIC** (⌘⌥., roter Knopf oder Fußschalter).
   Lautstärke am Interface vorher niedrig stellen.
2. Jede Probe einzeln. Vor einer neuen Probe kurz PANIC drücken, damit nichts nachklingt. Nach PANIC spielt eine
   Fläche/Taste erst nach neuem Betreten bzw. neuem Drücken wieder.
3. Ergebnis je Schritt: **ja** (wie erwartet) / **nein** / **anders: …** (kurz, was passiert ist).
4. Fehlerfenster fotografieren. Bei Absturz: Uhrzeit notieren, Planarium neu starten, weitermachen.
5. Nur mit einem Bundle aus `~/Planarium-Bereit-lokal/` testen; Buildnummer steht unter „About Planarium“.
6. Nichts in den Einstellungen „Scanner Development“ oder „Support“ ausführen, wenn der Test es nicht verlangt.
7. Rückmeldung in Stichworten genügt, z. B. „T4.3 nein, Wand spielt rechts“.

## Vorbereitung (einmal)

- [ ] Bundle starten (Doppelklick). Notieren: Buildnummer aus „About Planarium“ = ______
- [ ] Audio-Interface verbunden, Lautstärke niedrig.
- [ ] Scanner am USB-Seriell-Adapter, eingeschaltet, Spielbereich frei.
- [ ] Optional: PS5-Controller per Bluetooth verbunden; FCB1010/Wino2 eingeschaltet.

## Kurztest (10 Minuten, nach jedem neuen Bundle)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| K1 | App starten | Fenster erscheint, kein Fehler | |
| K2 | Scanner verbindet (von selbst oder „Connect“) | grün „Ready – 361 points, ~25 Hz“ | |
| K3 | „Capture room“, Hände raus | „Room contour captured“, Wände spielen nicht | |
| K4 | „Factory 00 Blank Channel“ laden, dann „Harmonie 01 Ruhe und Spannung“, Hand ins Feld | Ton erklingt (Apple-Klang), Scheibe folgt der Hand | |
| K5 | Hand halten, PANIC | Ton sofort aus | |
| K6 | Preset speichern unter „Test K“, anderes Preset laden, „Test K“ wieder laden | gleiches Instrument, gleiche Klänge | |
| K7 | App beenden (⌘Q) | beendet ohne Hänger, kein Ton bleibt | |

## T1 · Start und Fenster (A 3)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T1.1 | ⌘1, ⌘2, ⌘3, ⌘4 nacheinander | Setup, Layers, Cell, Strip blenden aus/ein | |
| T1.2 | ⌘⇧L | Beschriftungen unter Symbolen erscheinen/verschwinden | |
| T1.3 | Fenster schmal ziehen | Bereiche teilen sich Platz bzw. rutschen unter das Feld, nichts abgeschnitten | |
| T1.4 | ⌘⇧P | Band „PERFORM“, Bearbeiten gesperrt, Zoom geht | |
| T1.5 | ⌘⇧P erneut | vorheriges Layout zurück | |
| T1.6 | ⌘? | Hilfefenster öffnet | |

## T2 · Scanner-Verbindung (A 4)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T2.1 | Scanner aus, App starten | „No USB serial adapter found“ oder grauer Status, kein Hänger | |
| T2.2 | Scanner ein, Adapter einstecken | Einrichtung startet von selbst, grün nach höchstens ~30 s | |
| T2.3 | „Disconnect“ | grau; Planarium startet nicht von selbst neu | |
| T2.4 | „Connect“ | wieder grün, Rate ~25 Hz | |
| T2.5 | Während Spielen (Ton an): USB-Kabel ziehen | rot „Stream lost“, normaler Ton endet sofort | |
| T2.6 | Kabel wieder stecken, „Connect“ | grün, Spielen geht wieder | |
| T2.7 | App beenden, neu starten, während der Scanner noch sendet | Planarium übernimmt den laufenden Datenstrom (schnell grün) | |

## T3 · iPhone-Simulation (A 4.3) – optional

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T3.1 | Scanner trennen, „Input“ → „iPhone Simulation“, Simulation wählen, „Connect“ | oranges „SIMULATION“, Punkte im Feld | |
| T3.2 | Während Messung „Input“ umschalten | abgelehnt mit Hinweis | |

## T4 · Raum und Erkennung (A 5)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T4.1 | „Capture room“, Hände raus | Countdown 3-2-1, nach ~5 s „Room contour captured · wall spread ±N cm“ | |
| T4.2 | Während Countdown „Cancel capture“ | Abbruch, alte Kontur bleibt | |
| T4.3 | Hand an die Wand halten | spielt nicht (innerhalb Toleranz) | |
| T4.4 | „Contour tolerance“ auf 30 cm | Hand nahe der Wand spielt nicht mehr | |
| T4.5 | Standardwerte. Eine Hand bei 60 cm, die andere bei 1 m, seitlich so weit auseinander, dass beide frei sichtbar sind (~60 cm) | zwei Scheiben | |
| T4.6 | Gleiche Haltung, „Minimum angle“ schrittweise erhöhen (30°, 45°, 60°) | ab einem Winkel spielt nur noch die nähere Hand; Winkel notieren | |
| T4.6b | *Beobachtung, kein festes Soll.* „Minimum angle“ auf „Off“. Flache Hand bei 80 cm, zweite Hand seitlich direkt daneben, aber ~15–20 cm näher am Scanner (Stufe) | bei „Minimum gap“ 10 cm zwei Scheiben, bei 30 cm eine? Notieren, was passiert | |
| T4.7 | Hand langsam über eine Zellgrenze bewegen | kein Flattern (sonst „Hold margin“ +2 cm: besser?) | |
| T4.8 | „Show raw scan“ ein | Rohpunkte inkl. Wände sichtbar; Spielen unverändert | |
| T4.9 | Konturstift: Linie quer durchs Feld zeichnen | hinter der Linie spielt nichts | |
| T4.10 | Preset wechseln | Raumkontur bleibt (gehört zum Lauf, nicht zum Preset) | |
| T4.11 | App neu starten | Raumkontur ist weg (wird nie gespeichert) | |

## T5 · Spielfeld bearbeiten (A 6)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T5.1 | „Factory 00 Blank Channel“ laden, „Surfaces“, R: Rechteck ziehen; im Inspector „Note“ C4 auf „Ch 1“ | Fläche erscheint, spielt beim Hineingreifen | |
| T5.2 | C: Kreis; G: Vieleck mit 5 Klicks + Enter; S: Ringsektor | alle drei Formen entstehen | |
| T5.3 | V: Fläche wählen, an Anfassern drehen und vergrößern | Form folgt, Zellen werden neu berechnet | |
| T5.4 | Pfeiltasten, dann ⇧+Pfeil | 1 cm bzw. 10 cm Verschiebung | |
| T5.5 | ⌘D, dann Rechtsklick → „Mirror left/right“ | Kopie, gespiegelt | |
| T5.6 | ⌘Z mehrfach, ⌘⇧Z | Schritte zurück/vor | |
| T5.7 | P (Audition): mit Maus ins Feld drücken | spielt ohne Scanner; Loslassen beendet | |
| T5.8 | „Cells“, B: malen; E: radieren | Zellen entstehen/verschwinden, ein Rückgängig-Schritt je Strich | |
| T5.9 | „Cell size“ 1 cm ↔ 10 cm | vorhandene Zellen bleiben | |
| T5.10 | „Mirror horizontally“ | Feld gespiegelt, Spielen stimmt mit der Hand überein | |
| T5.11 | In Perform: versuchen zu malen | gesperrt | |

## T6 · Ebenen und Zuweisung (A 7)

Ausgang: „Factory 00 Blank Channel“ mit einer gezeichneten Fläche (wie T5.1).

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T6.1 | Ebene: „Type“ „Scale“, C-Dur, From C3 To C5 | Hand über die Fläche spielt Tonleiter in Pfeilrichtung | |
| T6.2 | „Direction“ um 180° drehen | Tonleiter läuft andersherum | |
| T6.3 | „Chord“, Akkord wählen | Akkord erklingt | |
| T6.4 | „Transition“ „Legato“ / „Retrigger“ | gleitend / jeder Ton neu angeschlagen | |
| T6.5 | „Hold till next trigger“: hinein, heraus | Ton bleibt nach dem Herausgehen, bis ein neuer kommt | |
| T6.6 | „Toggle“: hinein, heraus, nochmal hinein | an … bleibt an … aus | |
| T6.7 | „Controls“ CC 1 auf ein MIDI-Ziel, Hand bewegen | Wert ändert sich gleichmäßig (Output Monitor/Synth) | |
| T6.8 | „AU-Parameter“ z. B. Filter-Cutoff | Klang ändert sich mit der Hand | |
| T6.9 | Ebene „M“ (stumm) | spielt nicht; Solo „S“ einer anderen Ebene: nur diese spielt | |
| T6.10 | Kanal löschen, auf den eine Ebene zeigt | Ebene zeigt „missing channel“, bleibt stumm | |
| T6.11 | Zelle wählen, im Zell-Inspector eigenen Ton setzen, „Reset to layer“ | eigener Ton, dann wieder Ebenenwert | |

## T7 · Szenen (A 8)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T7.1 | Zwei Ebenen, eine stumm, „Add scene“; umgekehrt, zweite Szene | zwei Szenen | |
| T7.2 | Szenen anklicken | jeweils die richtige Ebene spielt | |
| T7.3 | Ton halten, Szene wechseln | Ton endet nicht sofort, sondern beim Verlassen der Zelle | |
| T7.4 | Ebene mit „Scene switch“ → „Next“, Hand hinein | Szene wechselt einmal; erst nach Verlassen erneut | |

## T8 · Klang (A 9)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T8.1 | Ausgang wie T6. „Add channel“, Instrument (z. B. „DLSMusicDevice“) wählen, die Ebene im Inspector auf diesen Kanal stellen | Kanal lädt, Fläche spielt mit ihm | |
| T8.2 | „Edit“ | Plug-in-Fenster öffnet | |
| T8.3 | Effekt einsetzen, Wert verstellen, Bypass an, spielen, Bypass aus | Effekt aus/an, Wert unverändert | |
| T8.4 | Fader, M, S, Pan (Doppelklick = Mitte) | wirken hörbar | |
| T8.5 | Laut spielen bis Rot, 2 s warten | rote Anzeige geht von selbst aus; Klick löscht sofort | |
| T8.6 | Arpeggiator einsetzen, Rate 1/16, „Sync to beat“ | Arpeggio im Tempo | |
| T8.7 | Audioausgang wechseln | Ton kommt aus dem gewählten Gerät | |
| T8.8 | MIDI-Ziel „Virtual source“, in Logic/MainStage „Planarium“ als Eingang | Noten kommen an | |
| T8.9 | ⌘⇧M | Output Monitor zeigt laufende Noten | |
| T8.10 | Instrument wechseln (z. B. Cardinal → Surge XT) | kein Absturz, kein Knacken | |
| T8.11 | Kanal-Preset speichern und in neuem Kanal laden | gleiches Instrument und Einstellungen | |

## T9 · Tempo und Clock (A 10)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T9.1 | T viermal im Takt tippen | BPM folgt | |
| T9.2 | „Send“ an ein Effektgerät/IAC, Transport starten | Gerät läuft im Tempo | |
| T9.3 | „Stop transport“ während ein Ton klingt | Clock stoppt, **Ton klingt weiter** | |
| T9.3b | PANIC | Transport stoppt und alle Töne enden | |
| T9.4 | „Receive“ von einer Quelle | „Ext“, BPM folgt; Quelle aus → „External clock lost“ | |

## T10 · Presets (A 11)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T10.1 | Etwas ändern | oranger Punkt | |
| T10.2 | Anderes Preset wählen | Rückfrage mit Grund; „Cancel“ → nichts ändert sich | |
| T10.3 | „Don't Save“ | neues Preset geladen, „nothing started“ | |
| T10.4 | Werkspreset ändern, ⌘S | Vorschlag „<Name> Copy“, Werkspreset unverändert | |
| T10.5 | ⌘⇧E exportieren, Datei mit ⌘⇧I wieder importieren | erscheint als „Name 2“ | |
| T10.6 | Preset löschen | Rückfrage, dann weg | |
| T10.7 | „Reopen last preset“ an, App neu starten | letztes Preset und letzte Szene wieder da | |
| T10.8 | Plug-in-Einstellung ändern, speichern, neu starten, laden | Einstellung erhalten (DLS: gewähltes Programm?) | |

## T11 · Game-Controller (A 12) – mit PS5-Controller

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T11.1 | „Factory 02 Controller First Notes“ laden, Tasten drücken | Töne | |
| T11.2 | Lichtleiste beobachten | Farbe der gespielten Belegung | |
| T11.3 | Taste belegen: „Note“, „Toggle“ | an/aus bei jedem Druck | |
| T11.4 | Stick als „Scale“ mit 8 Sektoren | Töne je Richtung | |
| T11.5 | Trigger als „Controller (CC)“ | Wert folgt dem Druck | |
| T11.6 | Scanner und Controller auf denselben Kanal (Noten) | zweite Quelle stumm, Hinweis „Silent: …“ | |
| T11.7 | Controller ausschalten, während Taste gehalten | Ton endet | |
| T11.7b | Taste mit „Toggle“ an, Controller ausschalten | Ton endet (beim Controller enden auch gehaltene) | |
| T11.8 | Ohne Controller: Maus auf den gezeichneten Controller | „Simulation“, spielt | |
| T11.9 | Batterieanzeige oben in der Controller-Ansicht | Prozent sichtbar; notieren, ob sie mit macOS übereinstimmt | |
| T11.10 | „Swipe right“ als „Next scene“ belegen, mit einem Finger nach rechts wischen | Szene wechselt einmal | |
| T11.11 | „Spread“ als „Controller (CC)“ belegen, zwei Finger auseinander | Wert steigt | |
| T11.12 | Ansicht „Scan“ wählen, Controller-Taste drücken | spielt trotzdem (Ansicht schaltet nichts ab) | |

## T12 · MIDI-Quellen und Bühne (A 13, A 14)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T12.1 | „MIDI Controllers“ → „+“ → Wino2-Eingang | Punkt grün „Connected“ | |
| T12.2 | Ohr, Taster 2 treten | Belegung erscheint; Klang wählen; Treten spielt | |
| T12.3 | Taster halten, Wino2 ausschalten | Ton aus, Punkt orange „Device not found“ (bleibt der Punkt grün: notieren – dann meldet macOS den Verlust nicht) | |
| T12.3b | Belegung mit „Toggle“ an, Wino2 ausschalten | Ton aus (bei MIDI-Verlust enden auch gehaltene) | |
| T12.4 | Wino2 ein | Punkt grün, spielt ohne neues Einrichten | |
| T12.5 | „Panic Footswitch“ lernen (Taster 10), Ton halten, treten | alles aus | |
| T12.6 | „Stage Control“: Next/Previous preset, Szene 1–7 lernen, treten | Preset/Szene wechselt | |
| T12.7 | Mit ungespeicherter Änderung „Next preset“ treten | kein Wechsel, Hinweis | |
| T12.8 | Perform ein, ganze Bühnenrunde spielen (5 Min.) | nichts hängt, kein Bearbeiten möglich | |
| T12.9 | Mac schlafen legen während Ton | Ton aus; nach Aufwachen spielt es wieder | |

## T13 · Patch-Assistent (A 16)

Vorher: ein Klangkatalog `sounds.json` (siehe A 17) liegt bereit.

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T13.0 | Klangkatalog nach Anleitung A 17.1 anlegen | `kit sounds` listet den Klang | |
| T13.1 | „Patch Assistant“, Katalog wählen, Wunsch, Kopieren | „Request copied (1 of 3)“ | |
| T13.2 | In eine KI einfügen, Antwort einfügen, prüfen | Bild + Plan oder rote Liste | |
| T13.3 | Bei roter Liste: Korrekturbitte kopieren, neue Antwort prüfen | Zähler „2 of 3“ | |
| T13.4 | Vorschlag übernehmen | neues Preset, geladen; nichts überschrieben | |
| T13.5 | Mit ungespeicherter Änderung übernehmen, „Cancel“ | Stand unverändert; Vorschlag liegt trotzdem in der Bibliothek | |
| T13.6 | Wunsch ändern | Vorschlag verschwindet, Zähler 0 | |
| T13.7 | *(ab 1119, nur mit deiner Freigabe und eigenem Schlüssel)* „Claude“, Schlüssel speichern | „Key saved in the keychain …“ | |
| T13.8 | Senden | Frage „Send to api.anthropic.com?“; nach Zustimmung Antwort ≤ 120 s, dann Vorschlag oder Liste | |
| T13.9 | App beenden, neues Bundle installieren, Schlüssel noch da? | „Key stored“ sichtbar. Fragt macOS nach Schlüsselbund-Zugriff: genauen Dialogtext und deine Entscheidung notieren, dann ob Senden geht | |
| T13.10 | Lokales Modell (Ollama) „Address“ `http://127.0.0.1:11434/v1`, Modellname, Senden | keine Zustimmungsfrage, kein Schlüssel nötig | |
| T13.11 | Während des Wartens ⊗ | „Sending cancelled“, Zähler bleibt erhöht | |

| T13.12 | „Service“ Claude Code (Person mit Haken) | grün „Claude Code is signed in with your subscription“ | |
| T13.13 | Wunsch, Senden, Zustimmung „Anthropic through Claude Code“ | Vorschlag oder Liste in ≤ 180 s | |
| T13.14 | „Service“ Codex (Terminal), Senden, Zustimmung | Vorschlag oder Liste in ≤ 180 s | |
| T13.15 | Während des Wartens ⊗ | sofort „Sending cancelled“; in der Aktivitätsanzeige läuft kein `claude`/`codex` weiter | |
| T13.16 | Danach claude.ai bzw. ChatGPT-Nutzung ansehen | Nutzung erscheint beim Abo, nicht als API-Kosten | |

Für T13.7–T13.16 bitte notieren: gewählter Dienst und Adresse, Modell, ob Antwort/Vorschlag kam. **Nie den Schlüssel notieren.**

## T14 · Lösematrix (A 15) – wichtig, langsam durchgehen

Ausgang wie T6. Für jede Zeile: einmal mit **normalem** Ton und einmal mit **„Hold“/„Toggle“**-Ton. Vor jeder Zeile
frisch anschlagen (nach PANIC erst neu betreten/drücken).

**Scanner**

| Nr. | Auslöser | Normaler Ton | Hold/Toggle | Ergebnis |
|---|---|---|---|---|
| T14.1 | Hand verlässt Zelle | endet | bleibt | |
| T14.2 | USB-Kabel ziehen (unfreiwillig) | endet | **bleibt** | |
| T14.3 | PANIC (Knopf, ⌘⌥., Fußschalter) | endet | endet | |
| T14.4 | Preset wechseln | endet | endet | |
| T14.5 | „Disconnect“ (bewusst) | endet | endet | |
| T14.6 | Input auf iPhone-Simulation umschalten | endet | endet | |
| T14.7 | Mac schlafen | endet | endet | |
| T14.8 | App beenden | endet (auch am externen Synth!) | endet | |
| T14.9 | Szene wechseln | endet erst beim Verlassen | bleibt | |
| T14.10 | „Stop transport“ | klingt weiter | klingt weiter | |

**Controller und MIDI-Quelle** (siehe auch T11.7, T11.7b, T12.3, T12.3b)

| Nr. | Auslöser | Normaler Ton | Hold/Toggle | Ergebnis |
|---|---|---|---|---|
| T14.11 | Controller-Ton halten, Scanner-USB ziehen | klingt weiter | klingt weiter | |
| T14.12 | Controller ausschalten | endet | endet | |
| T14.13 | MIDI-Gerät aus (Punkt wird orange) | endet | endet | |
| T14.14 | PANIC | endet | endet | |

## T15 · Dauerlauf (vor einem Auftritt)

| Nr. | Schritt | Erwartet | Ergebnis |
|---|---|---|---|
| T15.1 | Perform, 60 Minuten mit Pausen spielen | keine Hänger, keine Aussetzer, Rate bleibt ~25 Hz | |
| T15.2 | Aktivitätsanzeige: CPU von Planarium im Leerlauf notieren | ____ % | |
| T15.3 | Am Ende PANIC und beenden | sauber beendet | |

## Rückmeldung

Bitte schicke: Buildnummer, Datum, und je Test die Nummer mit „ja/nein/anders: …“. Fotos von Fehlerfenstern dazu.
