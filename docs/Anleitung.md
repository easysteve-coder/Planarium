# Bedienungsanleitung – Planarium

Stand: 20.11.2026, Bundle 1118 (`2aa280c`). Abschnitt 16.3 (Senden an einen KI-Dienst) gilt ab Bundle 1119 (`f1da8e9`), 16.4 (Abo) ab dem Bundle danach.
Bezeichnungen von Knöpfen, Menüs und Feldern stehen so in Anführungszeichen, wie sie in der App erscheinen (Englisch).
Viele Knöpfe sind Symbole; fährst du mit der Maus darüber, erscheint ein Hinweis. Mit „Button labels“ (⌘⇧L) stehen
die Namen auch unter den Symbolen.

## Inhalt

1. [Was ist Planarium?](#1-was-ist-planarium)
2. [Schnellstart](#2-schnellstart)
3. [Das Fenster](#3-das-fenster)
4. [Scanner verbinden](#4-scanner-verbinden)
5. [Raum und Erkennung einrichten](#5-raum-und-erkennung-einrichten)
6. [Das Spielfeld bearbeiten](#6-das-spielfeld-bearbeiten)
7. [Ebenen: was eine Fläche spielt](#7-ebenen-was-eine-fläche-spielt)
8. [Szenen](#8-szenen)
9. [Klang: Mischpult, Instrumente, Effekte, MIDI](#9-klang-mischpult-instrumente-effekte-midi)
10. [Tempo und MIDI-Clock](#10-tempo-und-midi-clock)
11. [Presets](#11-presets)
12. [Game-Controller (PS5 DualSense)](#12-game-controller-ps5-dualsense)
13. [MIDI-Controller als Quelle](#13-midi-controller-als-quelle)
14. [Auf der Bühne](#14-auf-der-bühne)
15. [PANIC und wann Töne enden](#15-panic-und-wann-töne-enden)
16. [Patch-Assistent](#16-patch-assistent)
17. [Patch Construction Kit (Kommandozeile)](#17-patch-construction-kit-kommandozeile)
18. [Für Fortgeschrittene: Scanner-Werkzeuge](#18-für-fortgeschrittene-scanner-werkzeuge)
19. [Tastenkürzel](#19-tastenkürzel)
20. [Wenn etwas nicht geht](#20-wenn-etwas-nicht-geht)

---

## 1. Was ist Planarium?

Planarium macht einen SICK-PLS-Laserscanner zu einem räumlichen Instrument. Der Scanner tastet eine waagerechte
Ebene vor sich ab (−90° links bis +90° rechts). Wo deine Hand in diese Ebene greift, misst er einen Punkt.
Auf dem **Spielfeld** legst du fest, welche Stellen was spielen: Töne, Akkorde, Tonleitern, Reglerwerte oder
Szenenwechsel. Zusätzlich können ein Game-Controller (PS5 DualSense) und MIDI-Geräte (Tasten, Pedale) spielen.

Grundbegriffe:

| Begriff | Bedeutung |
|---|---|
| **Feld** | Die Draufsicht auf die Scan-Ebene. Der Scanner sitzt unten in der Mitte (r = 0). Maße in Zentimetern; Meter = Rohwert ÷ 100. |
| **Fläche** | Eine gezeichnete Form (Rechteck, Kreis, Vieleck, Ringsektor) im Feld. Aus ihr werden Zellen. |
| **Zelle** | Kleinster spielbarer Ausschnitt: ein Ringsegment (Abstand × Winkel) um den Scanner. |
| **Ebene** („Layer“) | Eine Gruppe von Flächen/Zellen mit einer gemeinsamen Aufgabe, z. B. „spielt C-Dur auf Kanal 1“. |
| **Kanal** | Ein Kanalzug im Mischpult: Instrument (Audio Unit), Effekte, Lautstärke, MIDI-Ziel. Bis zu acht Kanäle. |
| **Szene** | Merkt sich, welche Ebenen gerade spielen und welche stumm sind. |
| **Preset** | Ein komplettes Instrument: Kanäle, Ebenen, Szenen, Tempo, Erkennungseinstellungen, Controller-Belegung. |

Wichtig: Im Scannerfeld öffnen nur echte Messpunkte Töne; nichts wird „vorhergesagt“. Controller, MIDI-Geräte
und das Probehören mit der Maus („Audition“) spielen unabhängig davon. Die Felder des Scanners sind in
diesem Projekt **keine Sicherheitsfunktion**; Planarium ist ein Instrument.

## 2. Schnellstart

1. Scanner mit dem USB-Seriell-Adapter an den Mac anschließen und einschalten. Planarium starten.
   Planarium sucht den Scanner von selbst; sonst links im Bereich „Setup“ auf „Connect“ (Symbol Kette).
2. Warten, bis der Status grün „Ready – 361 points, …“ zeigt. Oben rechts in der Kopfzeile steht dann „Scanner“ mit Hz-Zahl.
3. Hände aus dem Spielbereich. Unter „Detection“ → „Room“ auf „Capture room“ klicken. Nach dem Countdown (3-2-1)
   werden 125 Scans aufgenommen. Danach zeigt eine gestrichelte Linie die Raumkontur; Wände spielen nicht mehr.
4. In der Presetleiste das Menü „– select –“ öffnen und **„Factory 00 Blank Channel“** laden. Das gibt dir einen
   Kanal mit dem eingebauten Apple-Klang (DLSMusicDevice).
5. Danach **„Harmonie 01 Ruhe und Spannung“** laden. Die Harmonie-Presets bringen keinen eigenen Klang mit, sondern
   spielen auf dem vorhandenen ersten Kanal – deshalb zuerst Schritt 4.
6. Hand in den Bereich halten: eine bernsteinfarbene Scheibe zeigt, wo der Scanner dich sieht. Klingt es, passt alles.
   (Für den PS5-Controller statt Scanner: „Factory 02 Controller First Notes“ laden und Tasten drücken – dieses
   Preset hat keine Scannerflächen.)
7. Hängt ein Ton: **PANIC** (roter Knopf am Master-Kanalzug oder ⌘⌥.).

## 3. Das Fenster

### 3.1 Kopfzeile

Von links nach rechts: Presetname („Untitled“, wenn keins geladen ist) und aktive Szene („No scene“), die Schalter
„Setup“, „Layers“, „Cell“, „Strip“ (⌘1–⌘4) zum Ein- und Ausblenden der Bereiche, „BPM“ (30–300) mit
„Tap Tempo (T)“, „Play transport“/„Stop transport“ (startet/stoppt nur die MIDI-Clock, **nicht** die Töne –
dafür PANIC), eine Mini-Klaviatur (öffnet den „Output Monitor“, ⌘⇧M) und
die Eingangsanzeige: Punkt grün/rot/grau, „Scanner“ oder „iPhone Simulation“ und die Rate in Hz, „Disconnected“
oder „Input lost“.

### 3.2 Bereiche

| Bereich | Inhalt |
|---|---|
| **Setup** (links) | Scanner-Verbindung, Umschalter Scanner/iPhone-Simulation, Diagnose. |
| **Feld** (Mitte, immer sichtbar) | Spielfeld mit Werkzeugleiste, Szenenleiste, „Detection“. |
| **Layers** | Ebenenliste und Ebenen-Inspector (was die Ebene spielt). |
| **Cell** | Zell-Inspector (Werte einzelner Zellen). |
| **Strip** | Das Mischpult („MIXER“) mit allen Kanalzügen und dem Summenzug. |

Ist das Fenster schmal, teilen sich „Layers“ und „Cell“ einen Platz mit einem Umschalter „Inspector“; ist es noch
schmaler, rutschen die Bereiche unter das Feld.

### 3.3 Bearbeiten und Spielen

- **Edit** ist der normale Zustand: alles lässt sich bearbeiten.
- **Perform** (⌘⇧P, Knopf „Perform“ mit Mikrofon-Symbol) ist für die Bühne: Ein bernsteinfarbenes Band „PERFORM ·
  ⌘⇧P to edit“ erscheint, gezeigt werden nur Feld, kompaktes Mischpult, Presetleiste und Raumanpassung. Malen,
  Verschieben und Auswählen sind gesperrt („Locked in Perform mode · ⌘⇧P to edit“). Zoomen geht weiter.
  „Edit ⌘⇧P“ stellt dein vorheriges Layout wieder her.
- Vollbild (grüner Fensterknopf) ist davon unabhängig.

## 4. Scanner verbinden

### 4.1 Normal verbinden

Im Bereich „Setup“ unter „Connection“:

| Element | Wirkung |
|---|---|
| „Choose port“ (Kabelsymbol) | Port wählen. Angeboten werden nur USB-Seriell-Adapter (`usbserial`, `usbmodem`, `SLAB_USBtoUART`, `wchusbserial`). |
| „Show all ports“ | Zeigt auch alle anderen seriellen Ports. |
| „Refresh ports“ | Liste neu einlesen. |
| „Connect“ (Kette) | Mit dem gewählten Port verbinden. |
| „Connect automatically“ (Zauberstab) | Alle passenden Adapter der Reihe nach probieren: „Searching for scanner (n/N): …“. |
| „Disconnect“ (x) | Verbindung trennen. |

Was „Connect“ tut: Planarium hört zuerst nur zu (500000, 38400 und 9600 Baud). Sendet der Scanner schon im
Vollmodus, wird dieser Datenstrom ohne einen einzigen Befehl übernommen. Sonst meldet sich Planarium beim Scanner an,
stellt 500000 Baud und den Vollscan ein („Full scan 361“: 361 Punkte, etwa 25 Hz). Fertig ist es nach drei
fehlerfreien Profilen. Dafür benutzt Planarium das öffentliche Standardpasswort des Herstellers; hat dein Scanner ein
anderes, trägst du es unter Einstellungen → „Scanner Development“ → „Scanner password (8 bytes)“ ein.

Steckst du den Adapter an, startet die Einrichtung von selbst. Hast du bewusst getrennt oder abgebrochen, wartet
Planarium bis zum nächsten Klick auf „Connect“.

### 4.2 Statusanzeige

| Symbol | Bedeutung |
|---|---|
| grauer Kreis | „Not connected.“ |
| oranger gepunkteter Kreis | beschäftigt, z. B. „Checking identity.“ |
| grüner Punkt | „Ready – N points, X Hz.“ |
| rotes Dreieck | „Stream lost: …“ → nächster Schritt „Reconnect.“ |
| oranger Punkt | iPhone-Simulation aktiv |

Kommen 0,35 s lang keine Daten, gilt der Eingang als verloren: die Anzeige wird rot, normale Töne enden (siehe
Abschnitt 15). Planarium verbindet sich danach **nicht** von selbst neu – „Connect“ klicken.

Findet Planarium gar keinen Adapter: „No USB serial adapter found · connect the scanner cable“.

### 4.3 iPhone-Simulation

Statt des Scanners kann eine iPhone-Simulation Messdaten liefern. Im Bereich „Setup“ oben „Input“ auf
„iPhone Simulation“ stellen (geht nur, solange keine Messung läuft). Über „Select simulation“ (iPhone-Symbol) die
Simulation wählen, „Connect“. Ein oranges „SIMULATION“-Schild zeigt den Zustand. Erscheint „Allow local network
access in macOS, then connect again.“, in den Systemeinstellungen den Zugriff aufs lokale Netz erlauben.

## 5. Raum und Erkennung einrichten

Über dem Feld liegt die aufklappbare Zeile „Detection“. Sie hat sechs nummerierte Stufen („Step n of 6“).
Die Einstellungen werden im Preset gespeichert; die **Raumkontur** nicht (der Scanner reist zu Auftritten).

### 5.1 Raum („Room“)

- „Capture room“: Countdown „Hands out · 3/2/1“, dann 125 Scans (etwa 5 s). Danach „Room contour captured · wall
  spread ±N cm“; der Konturfilter ist eingeschaltet. Alles, was weiter weg ist als die Wand (minus Toleranz),
  spielt nicht.
- „Cancel capture“ bricht ab. Abbruchgründe stehen in der Statuszeile (z. B. „scanner input lost“).
- „Contour tolerance“ (1–30 cm, Standard 5 cm): wie nah an der Wand noch gespielt wird.
- Anzeige: „Contour steady“ oder „N restless beams“ (Strahlen, die mehr als 8 cm schwanken, orange Punkte).
- „Room contour does not match scanner settings. Capture it again.“ → neu erfassen.
- Ein zweites „Capture room“ ersetzt die alte Kontur.
- **Konturstift** (Stiftsymbol in der Werkzeugleiste): Kontur von Hand zeichnen; ⇧ = gerade Linie, ⌥ = radieren.
  Rechtsklick → „Clear drawn contour“.

### 5.2 Anpassen („Fit“)

„Fit to room“ legt die Spielfläche in den erfassten Raum; „Margin“ (0–50 cm) hält Abstand zur Wand.

### 5.3 Strahlen („Beams“)

„Virtual MMK“ (0,5° / 1° / 2° / „Adaptive“, Standard „Adaptive“), „Target width“ (1–5 cm, Standard 2),
„Softness“ (0–100 %, Standard 45 %). Sie bestimmen, wie fein der Scan ausgewertet wird.

### 5.4 Gruppen („Groups“)

Wie Messpunkte zu einer Hand zusammengefasst werden:
„Minimum gap“ (1–30 cm, Standard 10): springt der gemessene **Abstand zum Scanner** zwischen zwei benachbarten
Strahlen um mehr als diesen Wert, beginnt ein neues Objekt (eine Hand vor einer weiter entfernten Hand) – das ist
kein seitlicher Abstand ·
„Minimum points“ (1–10, Standard 1) · „Edge points“ (Aus/1/2, Standard 1) · „Core width“ (Aus–10 cm, Standard 3) ·
„Minimum angle“ (Aus–90°, Standard 20°): liegen zwei Objekte von der Seite gesehen enger als dieser Winkel
beieinander und ist eines weiter weg, spielt nur das nähere – die fernere Hand „verschwindet“ dann
(gleich weit entfernte Hände bleiben beide) ·
„Representative“ (Mean / Nearest / Median / Punkt + Versatz) und „Offset“ (0–10 cm): welcher Punkt die Hand vertritt.

### 5.5 Zeit („Time“)

„Smoothing“ (OFF / MEAN / MEDIAN / EXP), „Window“ (2–8 Scans, Standard 4), „Weight α“ (0,1–0,9, Standard 0,5),
„Confirmation“ (1–4 Scans: wie oft eine Zelle bestätigt werden muss, bevor sie spielt).

### 5.6 Zellen („Cells“)

„Snap“ (0–10 cm) und „Hold margin“ (0–5 cm): halten Werte an Zellgrenzen ruhig, damit nichts flattert.

### 5.7 Was du im Feld siehst

Jede erkannte Hand ist eine bernsteinfarbene Scheibe mit weißem Kern, ein weißer Punkt markiert den spielenden Punkt.
Schalter in der Werkzeugleiste: „Show raw scan“ (Rohpunkte inkl. Wände, zur Diagnose), „Merge zones“,
„Show inactive scene layers“, „Scanner flag bits“ (siehe 18.4).

**Faustregel:** Erst „Capture room“, dann die Standardwerte lassen. Flattert ein Ton an einer Grenze, „Hold margin“
oder „Confirmation“ erhöhen. Fehlt eine zweite Hand neben der ersten, „Minimum angle“ verkleinern; verschmelzen eine
nahe und eine ferne Hand, „Minimum gap“ verkleinern.

## 6. Das Spielfeld bearbeiten

### 6.1 Flächen- und Zellen-Editor

Oben in der Werkzeugleiste schaltest du zwischen **„Surfaces“** (Standard: ganze Formen zeichnen) und **„Cells“**
(einzelne Zellen wie in älteren Presets) um.

**Flächen-Werkzeuge** (Buchstabe = Taste):

| Werkzeug | Bedienung |
|---|---|
| „Select (V)“ | Klick wählt eine Fläche, ⇧ fügt hinzu, Ziehen verschiebt, Ziehen auf leerem Feld zieht einen Auswahlrahmen, Anfasser ändern Größe und Drehung, ⌫ löscht, Pfeile 1 cm (⇧ 10 cm), ⌘D dupliziert, Esc bricht ab. |
| „Rectangle (R)“ | Ziehen zeichnet; ⇧ = Quadrat, ⌥ = von der Mitte aus. |
| „Circle (C)“ | Von der Mitte zum Rand ziehen. |
| „Polygon (G)“ | Klicks setzen Ecken; Enter oder Doppelklick schließt; ⌫ nimmt die letzte Ecke zurück; Esc verwirft. |
| „Ring sector (S)“ | Zwischen zwei Abständen und zwei Winkeln vom Scanner aus ziehen. |
| „Hand (H)“ | Ansicht verschieben. |
| „Audition (P)“ | Mit gedrückter Maus spielen (Probehören ohne Scanner); Loslassen beendet normale Töne (gehaltene/umgeschaltete bleiben wie beim Spielen). |

Rechtsklick auf eine Fläche: „Duplicate“, „Mirror left/right“, „Delete“. Mauszeiger zeigen „Move surface“,
„Resize“, „Rotate“, „Locked“. „Measuring grid“ blendet ein 10 cm / 10°-Hilfsraster ein (ändert nichts am Instrument).

**Zellen-Werkzeuge:** „Select (V)“, „Paint (B)“ (malt in die aktive Ebene, ein Rückgängig-Schritt je Strich),
„Erase (E)“ (löscht Zellen und eigene Werte), „Hand (H)“, „Audition (P)“. Die Leertaste schaltet vorübergehend auf
„Hand“. Doppelklick wählt eine zusammenhängende Insel. „Cell size“ (1, 2, 3, 4, 5, 10, 25, 50 cm) bestimmt die Ringtiefe;
der Winkelschritt passt sich an, damit Zellen etwa so breit wie tief sind. Vorhandene feine Zellen bleiben erhalten.
Im Flächen-Editor sind B und E gesperrt („Paint and Erase work on cells …“).

Rechtsklick auf Zellen: „Select layer“, „Playable (layer rule)“, „Note/chord…“, „CC value…“, „Remove own values“,
„Deactivate cells“, „Delete cells“, „Duplicate cells“, „Paint here in …“, „Move to layer“.

### 6.2 Ansicht

„Reset view“, „Zoom to measurement“, „Zoom out“/„Zoom in“ (oder ⌘−/⌘+, Scrollrad, Trackpad-Zoom), „Reset View“ ⌘0,
„Mirror horizontally“ (Feld spiegeln, wenn du hinter dem Scanner stehst).

### 6.3 Bearbeitungstasten

⌘Z / ⌘⇧Z rückgängig/wiederholen · ⌘A alles · ⌘C/⌘X/⌘V kopieren/ausschneiden/einfügen · ⌘D duplizieren ·
⌫ löschen · Pfeile verschieben · ⌥↑/⌥↓ Halbton höher/tiefer · ⌥⇧↑/⌥⇧↓ Oktave · ⌥⌘[ / ⌥⌘] Akkord umkehren.

### 6.4 Spielbereich

Im Flächen-Inspector unter „Selected playing area“: „Rectangle“ oder „Ring sector“ (Standard: 0–500 cm, −90…+90°).
„Outside“: „Refuse“ (Flächen außerhalb werden abgelehnt) oder „Clip“ (abgeschnitten).

## 7. Ebenen: was eine Fläche spielt

### 7.1 Ebenenliste („LAYERS“)

Knöpfe oben: „Select all layers“, „Import layers from preset“, „Add layer“, „Duplicate selected layer“,
„Delete layer“. Jede Zeile: Farbpunkt („Layer color“), Name, Szenenpunkte, Auge („Hide layer“/„Show layer“),
„M“ (stumm), Schloss („Lock layer“), „S“ (solo, ab zwei Ebenen). Unten „Move layer up/down“.
Rechtsklick: „Duplicate“, „Copy“, „Paste“, „Rename…“, „Color“, „Output“, „Controls“.
Mit ⇧/⌘ wählst du mehrere Ebenen; „Layer properties“ ändert dann alle zugleich.

### 7.2 Ausgang („OUTPUT“)

„Output“: „No output“, „AU instrument“ (ein Kanal des Mischpults), „MIDI“, „Scene switch“, „Release layer“,
„MIDI FX“, „Silence (All notes off)“.
„Controls“: „Notes“, „AU-Parameter“ (Regler eines Plug-ins), „All Notes Off“, „CC n“, „Program Change“,
„Pitch Bend“, „Pressure“; bei MIDI zusätzlich „MIDI channel“ 1–16.
Eine Ebene auf einem gelöschten Kanal zeigt „missing channel“ und bleibt stumm, bis du einen Kanal wählst.

### 7.3 Zuweisung („ASSIGNMENT“)

Für Noten:
- „Type“: „Single note“, „Scale“, „Random scale“, „Chord“.
- „Root“, „Scale“ („Chromatic“, „Major“, „Natural minor“, „Major pentatonic“, „Minor pentatonic“), Tonumfang
  „From“/„To“, „Direction“ (in welche Richtung die Töne über die Fläche laufen, in Grad).
- „Transition“: „Retrigger“ (jede Zelle neu anschlagen), „Legato“ (gleitend), „Overlap 35 ms“, „Hold till next
  trigger“ (Ton bleibt nach dem Verlassen, bis ein neuer kommt), „Toggle: on / next entry off“ (einmal hinein = an,
  nochmal hinein = aus). „Toggle guard“ (0–2 s) verhindert versehentliches Doppelschalten.
- „Common notes“: gemeinsame Töne beim Akkordwechsel „Keep“ oder „Retrigger“.
- „Apply assignment“ übernimmt, „Discard“ verwirft, „Reroll“ würfelt „Random scale“ neu.

Für Regler (CC, Pitch Bend, AU-Parameter): „Controller“ (0–127), „CC name“, „Minimum“, „Maximum“, „Direction“.

Im Flächen-Editor zeigt der Inspector dasselbe kompakter: „Note“, „Chord“, „Scale“, „CC“; „On release“
(„Retrigger“, „Legato“, „Hold until next“, „Toggle“); „Course“ („Linear“, „Slow start“, „Slow finish“);
„Arrow bearing“ und „Reverse arrow“ (Richtung des Verlaufs), „Gradient colours“.

### 7.4 Zellen-Inspector („CELL“)

Zeigt die gewählten Zellen („Ring x–y m · Angle a…b°“), woher der Wert kommt („Cell override“ oder „Layer default“)
und erlaubt eigene Werte je Zelle („Value 0…100 %“). „Reset to layer“ bzw. „Remove cell override“ entfernt sie.
Die Klaviatur setzt Noten/Akkorde: „Octave down/up“, „Velocity“ (1–127, Standard 100).

## 8. Szenen

Die Szenenleiste liegt über dem Feld.
- „Add scene“ (+): speichert, welche Ebenen gerade spielen (M aus) und welche stumm sind.
- Klick auf einen Szenennamen aktiviert ihn. Doppelklick benennt um.
- Rechtsklick: „Rename…“, „Update from current layers“, „Move left/right“, „Delete“.
- Die Punkte in der Ebenenliste zeigen und schalten, zu welchen Szenen eine Ebene gehört.
- Zum Umschalten mit der Hand: eine Ebene mit „Output“ → „Scene switch“ anlegen und als Ziel „Next“, „Previous“
  oder eine benannte Szene wählen. Eine Zelle schaltet erst wieder, nachdem du sie verlassen hast.
- Ein Szenenwechsel beendet keinen Ton; Töne stumm werdender Ebenen enden beim Verlassen ihrer Zelle.
  Stumme Ebenen starten keinen Ton.
- Szenen schalten nur Scanner-Ebenen. Controller- und MIDI-Belegungen spielen in jeder Szene.

## 9. Klang: Mischpult, Instrumente, Effekte, MIDI

### 9.1 Mischpult („MIXER“)

- „Add channel“: neuer leerer Kanal (bis zu acht). Rechtsklick auf einen Kanal: „Rename…“, „Color“, „Duplicate“,
  „Delete“ (Töne dieses Kanals werden gelöst; Ebenen behalten ihr Ziel und zeigen „missing channel“).
- Je Kanalzug: Fader (Lautstärke), „M“ (stumm), „S“ (solo), Pan (senkrecht ziehen, Doppelklick = Mitte),
  Pegelanzeige in dBFS hinter dem Fader. Die rote Übersteuerungsanzeige geht nach 2 s von selbst aus; Klick löscht sie sofort.
- „Send A“/„Send B“ sind beschriftet, aber noch ohne Funktion („Sends: in preparation“).
- Summenzug „SUM“/„Master“: Master-Fader (0 dB = unverändert), **„PANIC“**, Audioausgang, globales MIDI-Ziel.

### 9.2 Instrument und Effekte (Audio Units)

Jeder Kanal hat einen Instrumentplatz und Effektplätze (Inserts).
- „AU“ (Auswahl): „Choose an instrument or effect for this insert.“ Gezeigt werden die auf dem Mac installierten Audio Units.
- „Edit“: öffnet das Fenster des Plug-ins.
- Ein-/Aus-Knopf: Effekt umgehen (Bypass); er bleibt im Signalweg und behält seine Einstellung.
- Fehlt ein Plug-in auf diesem Mac: „Unavailable instrument“ / „Unavailable insert“; das Preset behält es trotzdem.
- In „Perform“ gesperrt.
- **Kanal-Presets**: Instrument, Effekte, Plug-in-Zustände und Bypass eines Kanals einzeln speichern/laden
  („New preset name“, „Include level and pan“, „Save“/„Load“).

### 9.3 MIDI-Effekte („MIDI FX“)

Bis zu vier Plätze je Kanal; „+“ („Add MIDI effect“) bietet „Chord“ und „Arpeggiator“ (ein Arpeggiator je Kanal).
Ziehen ordnet um, Rechtsklick entfernt.
- **Arpeggiator**: „Direction“ (Up, Down, Up/Down, Random, As Played), „Rate“ (1/4 … 1/32, auch Triolen),
  „Octaves“ 1–4, „Gate (%)“ 10–100 (Standard 50), „Swing (%)“ 0–75, „As Played velocity“ oder feste „Velocity“,
  „Sync to beat“ (startet auf dem nächsten Rasterpunkt). Bei normalem Spiel endet die Folge beim Loslassen;
  bei „Hold“/„Toggle“ läuft sie weiter, bis der Halteton gelöst wird (z. B. PANIC).
- **Chord**: „Mode“, „Key“, „Scale“, „Triad“/„Seventh“, „Open voicing“, oder selbst gelernte Akkorde
  („Learn: choose a trigger key, then chord notes“).

### 9.4 Audioausgang

Am Summenzug auf den Ausgangsknopf klicken („Master output · click to choose the audio device“): „Output“
(„System Output“ oder ein Gerät) und „Rate“ (Abtastrate).

### 9.5 MIDI-Ausgang

Planarium ist zugleich eine MIDI-Quelle namens „Planarium“ (für DAWs wie MainStage oder Logic).
- Summenzug „MIDI“: globales Ziel für alle Ebenen und Kanäle („Virtual source“ oder ein Gerät; „Refresh devices“).
- Je Kanal und je Ebene kann ein eigenes Ziel gewählt werden. Nicht angeschlossene Geräte bleiben gespeichert
  („Unavailable MIDI …“).

### 9.6 Output Monitor (⌘⇧M)

Zeigt live, welche Noten spielen („● Playing“, „◇ Held / Toggle“, Helligkeit = Anschlagstärke) und die letzten 200 Ereignisse.

## 10. Tempo und MIDI-Clock

- Kopfzeile: „BPM“ (30–300), „Tap Tempo (T)“ (auch Taste T), Transport starten/stoppen. Das Tempo steht im Preset.
- Einstellungen → „Tempo & Sync“ → „Clock direction“:
  - „Off“.
  - „Send“: Planarium ist Taktgeber (24 Clocks je Schlag, Start/Stop) an die gewählten „Clock destinations“
    (z. B. Delays, H90; für MainStage einen IAC-Bus).
  - „Receive“: Planarium folgt einer „Clock source“; die Kopfzeile zeigt „Ext“, „Tap Tempo“ ist dann gesperrt.
    Bei Ausfall erscheint „External clock lost“.
- Richtung, Ziele und Quelle merkt sich dieser Mac, nicht das Preset.

## 11. Presets

### 11.1 Presetleiste

| Knopf | Wirkung |
|---|---|
| Menü („– select –“) | Preset wählen und laden. Filter: „All presets“, „Scanner presets“, „Controller presets“. |
| „Save preset (⌘S)“ | Geladenes eigenes Preset überschreiben. |
| „Save preset as (⌘⇧S)“ | Unter neuem Namen speichern, mit „Description“ (bis 1000 Zeichen). |
| „Edit description“ | Beschreibung ändern. „About“ zeigt sie. |
| „Import presets (⌘⇧I)“ | Eine oder mehrere Dateien in die Bibliothek holen, ohne das aktuelle Preset zu wechseln. Gleiche Namen werden „Name 2“. |
| „Export preset (⌘⇧E)“ | Aktuelles Preset als Datei speichern. |
| „Delete preset“ | Geladenes eigenes Preset löschen (mit Rückfrage). |
| „Refresh preset list“ | Liste neu lesen. |

Ein oranger Punkt heißt „Unsaved changes“. Beim Laden mit ungespeicherten Änderungen fragt Planarium
„Save changes to “X”?“ mit „Save“, „Don't Save“, „Cancel“ und nennt, was sich geändert hat
(z. B. „Plugin settings changed · Scenes changed“). Nach dem Laden spielt nichts von selbst („Loaded: X – nothing started.“).
Namen: Buchstaben, Ziffern, Leerzeichen, - und _, 1–64 Zeichen.

### 11.2 Werkspresets

Werkspresets sind schreibgeschützt; „Save“ schlägt „<Name> Copy“ vor. Kategorien: „First Steps“, „Harmony“
(Harmonie 01–14, Harmony 15–30), „Controller“, „Templates“ („Factory 00 Blank Channel“, „Factory 01 MIDI Scale“) u. a.
Heißt ein eigenes Preset gleich wie ein Werkspreset, trägt das Werkspreset den Vorsatz „Factory · “.

### 11.3 Was im Preset steht – und was nicht

Im Preset: Kanäle mit Plug-ins und deren Einstellungen, Ebenen, Szenen, Tempo, Erkennungseinstellungen,
Controller- und MIDI-Quellen-Belegung, Ansicht.
Nicht im Preset (bleibt auf diesem Mac): Raumkontur, welches MIDI-Gerät eine MIDI-Quelle spielt, Clock-Richtung,
Fußschalter und Bühnensteuerung, Scanner-Port und -Passwort, Assistent-Schlüssel.

Ablage: `~/Library/Application Support/SickPLSMonitor/Presets/` (Dateien `*.sickpreset.json`).
Einstellungen → „Performance“ → „Reopen last preset“ öffnet beim Start das letzte Preset und die letzte Szene wieder.

## 12. Game-Controller (PS5 DualSense)

- Verbinden über die Bluetooth-Einstellungen von macOS. Es spielt immer genau ein Controller; ein zweiter ersetzt
  den ersten nicht. Andere erweiterte Gamepads funktionieren auch.
- Ansichtsschalter: „Scan“ zeigt das Scannerfeld, „Pad“ den Controller, „Both“ beides. Das ist **nur die Ansicht**:
  Scanner und Controller spielen unabhängig davon, was gerade gezeigt wird.
- Die Batterie des Controllers steht oben in der Controller-Ansicht (Symbol und Prozent, rot wenn knapp).
- In der Controller-Ansicht: „Click a part of the controller to set it up · its settings appear on the right“.
  Ohne Controller spielt die Maus den gezeichneten Controller („Simulation“; „Mouse mode“ „Select“/„Play“).
- Belegbar: alle Tasten (Cross, Circle, Square, Triangle, Steuerkreuz, L1/R1/L2/R2, L3/R3, Create, Options, Home,
  „Touchpad click“), „Left stick“, „Right stick“, „Touchpad“, „Touchpad, 2nd finger“ und Gesten auf dem Touchpad:
  „Spread“ (zwei Finger auseinander), „Twist left/right“ (zwei Finger drehen), „Swipe left/right/up/down“
  (ein Finger wischt). Beispiel: „Swipe right“ → „Scene switch“ „Next scene“. Die Lage-/Bewegungssensoren des
  Controllers sind nicht belegbar.
- Was eine Taste spielt: „Note“, „Scale“, „Chord“, „Controller (CC)“, „Scene switch“ („Next scene“,
  „Previous scene“, „Scene: …“). Sticks und Touchpad können in Sektoren geteilt werden („Sector n of m“).
  Übergang: „Play while held“, „Hold until next“, „Toggle“. Ziel: „Instrument“, „Insert n“, „Arpeggiator“,
  „Effect parameter“, „MIDI output“.
- „Controller feel“: „Starts at x %“, „Releases below x %“, „Sector margin“ (Sticks), „Plays from x %“ (Trigger).
- „Assistant“: Schlagzeug, Melodie oder Akkorde in einem Schritt belegen.
- Die Lichtleiste zeigt die Farbe der gerade gespielten Belegung.
- **Exklusiv:** Je Kanal gibt es genau eine Quelle für Noten und eine für Regler. Spielen Scanner und Controller
  dieselbe Klasse auf demselben Kanal, bleibt die zweite stumm („Silent: the scanner/other source already plays this
  output“). Lösung: dem Controller einen eigenen Kanal geben.

## 13. MIDI-Controller als Quelle

Tasten, Schalter und Pedale eines MIDI-Geräts (z. B. FCB1010) spielen Belegungen wie der Game-Controller.
Einstellungen → „MIDI Controllers“:
1. „+“ legt eine Quelle an („MIDI controller N“).
2. Gerät wählen („Choose a MIDI input“). Status: „Connected“ (grün), „Device not found“, „No device chosen on this Mac“.
3. Ohr-Knopf („Learn“) und am Gerät eine Taste drücken oder ein Pedal bewegen → eine Belegung entsteht.
   Die Art: „Held“ (spielt solange gedrückt), „Press“ (ein Ereignis je Druck, z. B. Programmwechsel),
   „Pedal / knob“ (Wert 0–127 oder Pitch Bend).
4. Dann wie beim Controller festlegen, was gespielt wird.

Was gespielt wird, steht im Preset; welches Gerät die Quelle ist, merkt sich dieser Mac. Meldet macOS das Gerät als
verschwunden, enden **alle** Töne dieser Quelle (auch gehaltene) und der Status wird orange. Sendet ein Gerät nur
nicht mehr, ohne dass sein Eingang verschwindet, kann Planarium das nicht bemerken.

## 14. Auf der Bühne

- **Perform** (⌘⇧P) sperrt das Bearbeiten (Abschnitt 3.3).
- Einstellungen → „Performance“:
  - „Reopen last preset“.
  - „Panic Footswitch“: „MIDI source“ wählen, Ohr-Knopf, Fußschalter treten. Auslöser: Note On, CC ≥ 64 oder
    Programmwechsel. Status „ready“ = bereit.
  - „Stage Control“: ein MIDI-Eingang, gelernte Tasten für „Next preset“, „Previous preset“, „Scene 1“ bis „Scene 7“
    und Panic. Der Blitz-Knopf neben einer Taste bedeutet „sendet nur an“ (für Taster, die nur einmal senden).
    Bei ungespeicherten Änderungen wechselt das Preset nicht, ein Hinweis erscheint stattdessen.
  - Beides merkt sich dieser Mac, nicht das Preset.
- Ruhezustand, Schlaf: Vor dem Schlaf werden alle Töne gelöst; nach dem Aufwachen spielt erst ein frisches Profil wieder.

## 15. PANIC und wann Töne enden

**PANIC** löst sofort alle Töne auf allen Kanälen und MIDI-Ausgängen und stoppt den Clock-Transport:
- roter Knopf „PANIC“ am Master-Kanalzug (wirkt schon beim ersten Klick),
- Menü „Instrument“ → „PANIC — All Notes Off“ (⌘⌥.), aus jedem Fenster,
- Panic-Fußschalter (Abschnitt 14).

Nach PANIC spielt eine Fläche oder Taste erst wieder, wenn du sie **neu** betrittst bzw. neu drückst: Hand einmal
heraus und wieder hinein, Taste loslassen und neu drücken.

Der Knopf „Stop transport“ in der Kopfzeile ist **kein** PANIC: er stoppt nur die MIDI-Clock.

Wann Töne enden – je nach Quelle:

| Ereignis | Scanner: normale Töne | Scanner: „Hold“/„Toggle“ | Controller | MIDI-Quelle |
|---|---|---|---|---|
| Hand verlässt die Zelle / Taste los | enden | bleiben | normale enden, Hold/Toggle bleiben | normale enden, Hold/Toggle bleiben |
| Scannersignal bricht unfreiwillig ab | enden | **bleiben** (Entscheidung 10.10.2026) | unberührt | unberührt |
| „Disconnect“, Eingangswechsel, Scanner-Rückstau über 2 s | enden | enden | unberührt | unberührt |
| Controller geht verloren (aus, Bluetooth weg) | unberührt | unberührt | **alle** enden | unberührt |
| macOS meldet MIDI-Eingang verschwunden | unberührt | unberührt | unberührt | **alle** enden |
| PANIC, Presetwechsel, Schlaf, Beenden | enden | enden | enden | enden |
| Instrument (Plug-in) eines Kanalzugs wechseln | enden auf diesem Kanal | enden auf diesem Kanal | enden auf diesem Kanal | enden auf diesem Kanal |
| Szenenwechsel | enden erst beim Verlassen | bleiben | unberührt | unberührt |
| „Stop transport“ | unberührt (nur Clock) | unberührt | unberührt | unberührt |

Töne starten und enden nie aufgrund einer Vorhersage, nur durch echte Ereignisse.

## 16. Patch-Assistent

Einstellungen → „Patch Assistant“. Du beschreibst in eigenen Worten, was du spielen willst; eine KI schreibt ein
Rezept; das Patch Construction Kit prüft es und zeigt es als **Vorschlag**. Nichts wird ohne deinen Klick geladen.
Das Kit prüft den Aufbau, nicht den Klang („structure checked, not listened to“).

### 16.1 Vorbereitung

„Sounds“ → Ordner-Knopf (📁) → den Klangkatalog `sounds.json` wählen. Nur Klänge aus diesem Katalog darf die KI
verwenden. Ohne Katalog geht der Assistent nicht; wie du einen anlegst, steht Schritt für Schritt in 17.1.

Die Knöpfe des Reiters sind Symbole: 📁 Katalog wählen · Kopier-Symbol = Anfrage kopieren · Papierflieger = senden ·
⊗ = Senden abbrechen · Siegel mit Haken = Antwort prüfen · Papierkorb = verwerfen · Pfeil zurück = Korrekturbitte ·
Ablage-Symbol = als Preset übernehmen.

### 16.2 Von Hand (Standard: Planarium selbst sendet nichts ins Netz)

1. „Service“: Kopier-Symbol („Copy and paste by hand“).
2. „Wish“ ausfüllen, Knopf „Create the request and copy it“. Die Anfrage liegt in der Zwischenablage.
3. In eine KI deiner Wahl einfügen, deren komplette Antwort in „Answer“ einfügen, Prüfknopf („Check the answer in the field“).
4. Ergebnis:
   - **Vorschlag**: Name, Bild der Zellen (weißer Punkt = Scanner, gestrichelt = Spielfläche) und Plan.
     Knopf „Save as a new preset and load it“: speichert unter neuem Namen (überschreibt nie) und lädt; bei
     ungespeicherten Änderungen kommt die gewohnte Rückfrage.
   - **„The kit refused the recipe:“** mit roter Liste: Knopf „Copy a repair request“ → Korrekturbitte an die KI.
   - **„To fix on this Mac“** (orange): Problem mit deinen Klangdateien; wird nicht an die KI gegeben.
5. Höchstens drei Anfragen je Wunsch („Requests: n of 3“), Korrekturbitten mitgezählt. Neuer Wunsch = neue Runde.

Die Anfrage liegt danach in der systemweiten Zwischenablage. Fügst du sie in einen Online-Chat ein, gibst du sie
bewusst an diesen Dienst weiter.

### 16.3 Senden an einen Dienst (ab Bundle 1119)

- „Service“ Wolke: **Claude (Anthropic) über die API**. Dafür brauchst du einen API-Schlüssel aus der
  Anthropic-Konsole; die API wird **separat nach Verbrauch abgerechnet** – ein Claude-Abo (Pro/Max) gilt hier nicht.
  „Model“ (Vorgabe `claude-opus-5-5`, änderbar), „Key“: Schlüssel einfügen und mit dem Schlüssel-Knopf in der
  Schlüsselbundverwaltung speichern („Remove the stored key“ löscht ihn). Mit deinem Abo statt API: Abschnitt 16.4.
- „Service“ Server: **OpenAI-kompatibler Server**, z. B. ein lokales Modell (Ollama, LM Studio).
  „Address“ mit `/v1` am Ende (Vorgabe `http://127.0.0.1:11434/v1`), „Model“ (z. B. `qwen2.5:14b`).
  Ein Server auf diesem Mac bekommt nie einen Schlüssel und braucht keine Zustimmung; fremde Server nur mit `https`.
- Senden mit dem Papierflieger, Abbrechen mit ⊗. Beim ersten Senden an eine fremde Adresse fragt Planarium
  „Send to …?“ und erklärt, was dorthin geht. Die Zustimmung gilt genau für diese Adresse.
- An die KI gehen nur: dein Wunsch, die Kit-Anleitung, Namen und Beschreibungen deiner Klänge, bei Korrekturen die
  bisherigen Antworten und die Fehlerliste. Nie: Klangdaten, Ordner, Presets. Der Schlüssel steht nie in diesem Text;
  er wird nur zur Anmeldung an genau den gewählten Dienst mitgeschickt (im Kopf der Anfrage), an einen Server auf
  diesem Mac gar nicht.
- Grenzen: höchstens 3 Anfragen je Wunsch. Was abgeschickt wurde, zählt – auch wenn es fehlschlägt oder du abbrichst;
  Fehler vor dem Absenden (kein Katalog, kein Schlüssel) zählen nicht. Nach der dritten Anfrage bleiben Antwort und
  Vorschlag stehen; eine neue Runde beginnt, sobald du den Wunsch änderst. Dazu: 120 s Wartezeit, zu große
  Antworten werden abgebrochen, Umleitungen nie befolgt. Lehnt das Modell ab, siehst du das.
- Jede Änderung von Wunsch, Klangkatalog, Dienst, Adresse, Modell oder Schlüssel beginnt eine neue Runde.
  Änderst du während des Wartens die Antwort, wird das Senden abgebrochen.

### 16.4 Mit deinem Claude- oder ChatGPT-Abo senden

Hast du ein Claude-Abo (Pro/Max) oder ein ChatGPT-Abo, kann Planarium deine eigenen Programme **Claude Code**
(`claude`) bzw. **Codex** (`codex`) benutzen. Dann brauchst du keinen API-Schlüssel, und es wird über dein Abo
abgerechnet.

Einmalig vorbereiten (Terminal, nicht in Planarium):
1. Programm selbst installieren (Planarium installiert nie etwas), z. B. mit Homebrew.
2. Anmelden: `claude` starten und mit deinem Claude-Konto anmelden bzw. `codex login` → „Sign in with ChatGPT“.

Danach in Planarium:
- „Service“: Symbol Person mit Haken = **Claude Code**, Symbol Terminal = **Codex**.
- Die Statuszeile zeigt grün „… is signed in with your subscription“ oder orange, was fehlt (nicht installiert,
  nicht angemeldet, nur mit API-Schlüssel angemeldet). Der Pfeil im Kreis prüft erneut.
- „Model“ leer lassen = das Standardmodell des Programms.
- Senden wie in 16.3; beim ersten Mal fragt Planarium, ob die Anfrage an Anthropic bzw. OpenAI gehen darf.
  Wartezeit höchstens 180 s (das Programm muss erst starten).

Was Planarium dabei tut:
- Es startet dein Programm in einem leeren Ordner, der danach gelöscht wird, und schaltet alle Werkzeuge und
  Erweiterungen des Programms ab: es kann keine Befehle ausführen und keine Dateien lesen. Es sieht nur die Anfrage.
- Es liest nie deine Anmeldung. Es fragt nur das Programm, wie es angemeldet ist, und sendet **nur bei einem Abo**.
  Ist das Programm mit einem API-Schlüssel angemeldet, wird nichts gesendet – es gibt keinen stillen Wechsel auf
  kostenpflichtige API-Abrechnung.
- Das Abo hat eigene Nutzungsgrenzen. Ist es ausgeschöpft, meldet das Programm einen Fehler.
- Claude Code läuft erst ab macOS 13; auf dem iMac mit macOS 12 gehen nur Codex, die API oder Kopieren.

## 17. Patch Construction Kit (Kommandozeile)

Für Bastler: Presets aus Textrezepten bauen. Ausführlich in `PatchKit/README.md`. Werkzeug bauen mit
`swift build --product planarium-preset-tool`, dann `… kit <Befehl>`:

| Befehl | Zweck |
|---|---|
| `sounds --catalog` | Klänge im Katalog auflisten |
| `import-state … --alias … --role instrument\|effect` | einen aufgenommenen Plug-in-Zustand als Klang aufnehmen |
| `import-preset --preset … --channel … --slot … --alias …` | einen Klang aus einem gespeicherten Planarium-Preset übernehmen |
| `check --recipe … --catalog …` | Rezept prüfen, Plan zeigen, nichts schreiben |
| `build --recipe … --catalog … --out X.sickpreset.json` | Preset bauen |
| `preview … --out preview.svg` | Bild der Zellen |

Rezeptversion 3 kann Noten, Tonleitern, Regler, Szenen, Controller- und MIDI-Belegungen und Arpeggiator.

### 17.1 Beispiel: einen Klangkatalog für den Assistenten anlegen

Voraussetzung: der Projektordner mit den Quellen und die Entwicklerwerkzeuge (Xcode bzw. Swift) im Terminal. Mit der
App allein lässt sich noch kein Klang in den Katalog holen. Ob Apple-DLS sein gewähltes Programm (z. B. Streicher)
nach dem Laden zuverlässig wiederherstellt, ist noch nicht nachgewiesen (Testanleitung T10.8).

1. In Planarium einen Kanal anlegen, Instrument wählen und einstellen (z. B. Apple „DLSMusicDevice“, Programm
   Streicher), den Kanal „Strings“ nennen. Effekte nach Wunsch dazu.
2. Preset speichern, z. B. „Klang Streicher“, dann mit „Export preset (⌘⇧E)“ als Datei in deinen Benutzerordner
   exportieren (`Klang Streicher.sickpreset.json`).
3. Terminal öffnen, in den Projektordner wechseln und einmal das Werkzeug bauen:
   ```sh
   swift build --product planarium-preset-tool
   TOOL="$(swift build --show-bin-path)/planarium-preset-tool"
   ```
4. Den Klang in den Katalog übernehmen (Katalogordner wird angelegt):
   ```sh
   $TOOL kit import-preset --catalog ~/Planarium-Studio/sounds.json \
     --preset "$HOME/Klang Streicher.sickpreset.json" --channel "Strings" --slot instrument \
     --alias dls.strings --description "Apple DLS, Streicher"
   ```
   Effekte genauso mit `--slot 1`, `--slot 2` … (Nummer des Effektplatzes) und eigenem `--alias`.
5. Prüfen: `$TOOL kit sounds --catalog ~/Planarium-Studio/sounds.json`.
6. Im Assistenten „Sounds“ → `~/Planarium-Studio/sounds.json` wählen.

## 18. Für Fortgeschrittene: Scanner-Werkzeuge

### 18.1 Einstellungen → „Scanner“

„Scanner password“: wird nur für die Schritte im Reiter „Support“ verwendet (genau 8 Byte). „Forget“ löscht es.
Für „Connect“ siehe 4.1.

### 18.2 Einstellungen → „Scanner Development“

Erst die normale Verbindung trennen. Jeder Sendeschritt wird einzeln ausgelöst und vollständig protokolliert:
„Record profiles · 10 s“ (Rohprofile aufnehmen, auch in Perform erlaubt, Ablage
`~/Library/Application Support/Planarium/Recordings`), Verbindung mit Port/Baudrate, Anmeldung, Baudwechsel,
Betriebsart, „Live Log“ mit „Save …“.

### 18.3 Einstellungen → „Support“

„Scanner Setup“ in sechs Handschritten (9600 Baud verbinden, Einstellmodus, Anmelden, 38400 Baud, verbinden,
MMK-Modus). Jeder Schritt fragt „Really: …?“. Protokoll „What happened so far“ mit „Copy“/„Save …“.
Nur für die Fehlersuche; der Normalweg ist „Connect“.

### 18.4 Gerätefelder und „Scanner flag bits“

- „Device fields“ (Werkzeugleiste) öffnet einen Offline-Editor für „Protective field“ (bis 4 m) und „Warning field“
  (bis 50 m) des Scanners. Diese Felder spielen nie, kommen nie ins Preset und sind **keine** Sicherheitsfunktion.
  „Export contour“ schreibt nur Diagnosebytes in eine Datei.
- „Scanner flag bits“ färbt die Rohpunkte nach ihrem 3-Bit-Wert (0…7) und zählt sie. Die Bedeutung der Bits ist
  nicht belegt.

## 19. Tastenkürzel

| Kürzel | Funktion |
|---|---|
| ⌘⌥. | PANIC — alle Noten aus |
| ⌘⇧P | Perform ein/aus |
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Setup / Layers / Cell / Channel strip ein/aus |
| ⌘⇧L | Button labels |
| ⌘S / ⌘⇧S | Preset speichern / speichern unter |
| ⌘⇧I / ⌘⇧E | Presets importieren / Preset exportieren |
| ⌘⇧M | Output Monitor |
| ⌘, | Einstellungen |
| ⌘? | Planarium-Hilfe |
| T | Tap Tempo |
| V, R, C, G, S | Flächen-Werkzeuge Select, Rectangle, Circle, Polygon, Ring sector |
| B, E, H, P | Paint, Erase, Hand, Audition |
| Leertaste | vorübergehend Hand |
| ⌘Z / ⌘⇧Z | Rückgängig / Wiederholen |
| ⌘A, ⌘C, ⌘X, ⌘V, ⌘D | Alles, Kopieren, Ausschneiden, Einfügen, Duplizieren |
| ⌫ | Löschen (beim Vieleck: letzte Ecke zurück) |
| Pfeile (⇧) | Auswahl 1 cm (10 cm) verschieben |
| ⌥↑ / ⌥↓, ⌥⇧↑ / ⌥⇧↓ | Halbton / Oktave transponieren |
| ⌥⌘[ / ⌥⌘] | Akkord umkehren |
| ⌘+ / ⌘− / ⌘0 | Zoom / Ansicht zurücksetzen |
| Esc | Abbrechen |

## 20. Wenn etwas nicht geht

| Meldung / Beobachtung | Was tun |
|---|---|
| Ton hängt | PANIC (⌘⌥.). Danach Fläche/Taste neu betreten bzw. neu drücken. |
| „No USB serial adapter found“ | Kabel/Adapter prüfen, „Refresh ports“, ggf. „Show all ports“. |
| „Scanner unreachable: no CRC-valid telegram …“ | Scanner an? Richtiger Port? Kabel? Nochmals „Connect“. |
| „Stream lost“ / „Input lost“ | Verbindung prüfen, „Connect“. Planarium verbindet nicht von selbst neu. |
| Wände oder Möbel spielen | „Capture room“ wiederholen (Hände raus), ggf. „Contour tolerance“ erhöhen. |
| Ton flattert an einer Grenze | „Hold margin“ oder „Confirmation“ erhöhen. |
| Zweite Hand fehlt | Neben der ersten: „Minimum angle“ verkleinern. Hinter der ersten: „Minimum gap“ verkleinern. |
| Controller spielt nicht | Controller verbunden (Batterie sichtbar)? Taste belegt, Kanal mit Instrument? „Silent: … already plays this output“ → eigener Kanal. (Der Ansichtsschalter „Scan/Pad/Both“ schaltet nichts frei.) |
| MIDI-Quelle orange „Device not found“ | Gerät einschalten/verbinden; die Belegung bleibt. |
| „Unavailable instrument“ | Plug-in auf diesem Mac nicht installiert. |
| Preset wechselt per Fußschalter nicht | Ungespeicherte Änderungen; erst speichern oder verwerfen. |
| Assistent: „To fix on this Mac“ | Klangkatalog oder Klangdatei prüfen; nicht die KI. |
