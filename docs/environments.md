# Umgebungen – dev, staging, prod (Aufträge 324-1 und 324-2)

Teil I ist das Umgebungskonzept (Auftrag 324-1, nichts gebaut). Teil II beschreibt den Umbau
der OpenTofu-Konfiguration auf zwei Umgebungen in AWS (Auftrag 324-2). Das
Deployment selbst und das Secrets-Konzept stehen in [deployment.md](deployment.md).

| Umgebung | Wo | Adresse (aktuell, ändert sich bei `destroy` + `apply`; immer aktuell: `vars.FRONTEND_URL` des GitHub Environments) |
|---|---|---|
| **dev** | Devcontainer / lokal ([webconsole/](../webconsole/)) | <http://localhost:8080/> |
| **staging** | AWS Learner Lab (die bisherige Umgebung, neu aufgebaut) | <http://tictactest-staging-frontend-cb946beded2f.s3-website-us-east-1.amazonaws.com/> |
| **prod** | AWS Learner Lab, neu | <http://tictactest-prod-frontend-af4d87553477.s3-website-us-east-1.amazonaws.com/> |

---

# Teil I – Umgebungskonzept (Auftrag 324-1)

## 1. Wozu mehrere Umgebungen?

### 1.1 Was gehört bei uns zur Umgebung?

| Bestandteil | bei TicTacTest in AWS |
|---|---|
| **Infrastruktur** | EC2-Instanz (Amazon Linux 2023, t3.micro) mit Elastic IP, Security Group, privater Bucket für die Jars, öffentlicher Bucket mit dem Frontend (S3 Static Website), Laufzeit aus cloud-init (Corretto 25, ttyd 1.7.7, nginx, systemd-Unit, `tictactest-deploy`), OpenTofu-State im S3-Bucket |
| **Konfiguration** | `config.js` mit der URL der Web-Konsole (von OpenTofu geschrieben), `max_players`, Instanztyp, Region, GitHub Variables (Instanz-ID, Bucket-Namen, URLs) |
| **Artefakt** | `tictactoe-X.Y.Z.jar` und `tictactest-frontend-X.Y.Z.zip` aus einem GitHub Release |
| **Daten** | keine Spielstände. Im Betrieb entstehen nur: `state/backend-version` in S3 (welche Version läuft), abgelegte Jars unter `/opt/tictactest/releases`, Logs (journald, nginx), SSM-Befehlsverlauf |
| **Personen** | Spielerinnen und Spieler (nur Browser), wir als Entwickler (AWS-Konsole, `tofu`, SSM), die Pipeline (AWS-Credentials als Secret), die Lehrperson (Review) |

### 1.2 Welche Probleme hätte eine zweite Umgebung verhindert?

| Problem aus den Web-App-Aufträgen | mit staging vor prod? |
|---|---|
| Smoke-Test konnte das Jar nicht lesen (`mktemp -d` nur für root lesbar) | **verhindert**: wäre beim ersten Deployment auf staging aufgefallen, prod hätte weiter die alte Version gespielt |
| `s3 sync` übersprang `version.json` (gleiche Grösse, altes Datum) | **verhindert**: die falsche Version im Frontend wäre bei der Abnahme auf staging aufgefallen |
| Farbe, Spielregeln, Manifest: jede sichtbare Änderung ging sofort an alle | **verhindert**: erst ansehen, dann freigeben |
| `v1.4.0` ohne Jar veröffentlicht (Störung bei GitHub) | **nicht verhindert**: Der Fehler lag im Release, nicht in der Umgebung. Er hätte aber nur staging getroffen, und auch dort lief die alte Version weiter |
| Erstes automatisches Deployment ohne GitHub Variables | **nicht verhindert**: ein Fehler in der Pipeline-Konfiguration, er trifft jede Umgebung |
| Learner-Lab-Konto weg, alles neu aufbauen | **nicht verhindert**: beide Umgebungen liegen im selben Konto |
| abgelaufene Learner-Lab-Credentials | **nicht verhindert**: gleiche Credentials für beide Umgebungen |

### 1.3 Warum genügt es nicht, lokal zu prüfen?

Lokal läuft die Web-Konsole in Docker (`webconsole/`), nicht auf Amazon Linux mit
systemd, nginx-Konfiguration aus cloud-init, Instance Profile, SSM und S3. Genau dort lagen
unsere Fehler: Dateirechte von `mktemp`, das Verhalten von `s3 sync`, `config.js` im Bucket.
Lokal testet man ausserdem den **eigenen Build**, nicht das Release-Artefakt. Und das
Deployment selbst (Skripte, Pipeline, Secrets) läuft lokal gar nicht.

### 1.4 Warum nicht direkt auf prod testen?

Weil echte Spielerinnen und Spieler die Fehler abbekommen: ein `systemctl restart` beendet
alle laufenden Partien, ein kaputtes Frontend zeigt eine leere Seite. Testen heisst auch
absichtlich Dinge kaputt machen (kaputtes Jar, Rollback, `destroy`). Das geht auf prod
nicht. Und Testdaten (später Ranglisten) würden die echten Daten verfälschen.

### 1.5 Wer arbeitet wo, wer bemerkt Fehler?

| Umgebung | arbeitet dort | bemerkt einen Fehler |
|---|---|---|
| dev | jede Entwicklerin, jeder Entwickler für sich | man selbst, sofort |
| CI | die Pipeline | die Pipeline (roter Check im PR) |
| staging | das Team, die Abnahme (bei uns: wir selbst, die Lehrperson im Review) | die Pipeline (Versionsprüfung, Smoke-Test), die Person bei der Abnahme |
| prod | Spielerinnen und Spieler | im schlechtesten Fall die Spielerinnen und Spieler. Darum prüft die Pipeline auch nach dem Deployment auf prod (`/version`, `version.json`) |

### 1.6 Was wird komplizierter?

1. **Mehr Konfiguration**: jede Umgebung hat eigene Werte (Instanz-ID, Buckets, URLs), die
   man verwechseln kann. Ein Deployment mit den Werten von prod statt staging ist schnell
   passiert.
2. **Mehrere Versionen gleichzeitig**: man muss wissen, was wo läuft. Die
   Änderungserkennung „seit dem vorherigen Tag“ stimmt nicht mehr (Szenario B).
3. **Hotfixes**: ein Fix für prod darf nicht den ungeprüften Stand von `main` mitnehmen.
   Dafür braucht es Branches von Tags und Cherry-Picks (Szenario C).
4. **Kosten und Aufwand**: zwei Instanzen kosten doppelt so viel Budget, beide müssen
   aktualisiert werden (Java-Updates, Learner-Lab-Session).
5. **Drift**: staging und prod laufen auseinander, wenn eine Änderung nur auf einer
   gemacht wird. Dann sagt ein Test auf staging nichts mehr über prod aus.

### 1.7 Genügt manchmal eine einzige Umgebung?

Ja: bei Prototypen, Lernprojekten oder internen Tools, die niemand produktiv nutzt, bei
einer statischen Seite, bei der ein Fehler niemandem schadet und ein Rollback Sekunden
dauert, oder wenn Feature-Flags und Canary-Releases das Risiko innerhalb von prod
begrenzen. TicTacTest hätte als Schulprojekt mit einer Umgebung leben können. Mit
Spielerinnen und Spielern und einer gespeicherten Rangliste nicht mehr.

### 1.8 Ergebnisse aus dem Plenum

> *Nach dem Plenum ergänzen: die drei wichtigsten Gründe der Klasse, die genannten
> Nachteile.*

Unsere drei Gründe: **(1)** Fehler im Deployment selbst (Rechte, `sync`, Konfiguration)
fallen erst in einer echten Cloud-Umgebung auf. **(2)** Ein Release wird abgenommen,
bevor ihn jemand spielt. **(3)** Wir können zerstörerisch testen (Rollback, kaputtes Jar,
`destroy`), ohne dass jemand eine Partie verliert. Was komplizierter wird: welche Version
läuft wo, und die Änderungserkennung muss das wissen.

---

## 2. Umgebungsmatrix

Legende: **[U]** in diesem Projekt umgesetzt (Auftrag 324-2 bzw. vorher), **[K]** gilt nur
konzeptionell.

| Kriterium | dev | staging | prod |
|---|---|---|---|
| Zweck | entwickeln, ausprobieren | Release prüfen und abnehmen, Deployment und Rollback üben, zerstörerische Tests | Spielen |
| Wer benutzt die Umgebung? | eine Entwicklerin / ein Entwickler | das Team, die Abnahme, die Pipeline | Spielerinnen und Spieler |
| Wo läuft sie? | Devcontainer, lokal (`webconsole/compose.yaml`) **[U]** | AWS (bestehende Umgebung) **[U]** | AWS (neu, gleiche Konfiguration) **[U]** |
| Was wird deployt? | lokaler Build (`./gradlew build`, `frontend/` direkt) **[U]** | Release-Artefakt (Jar + Zip vom GitHub Release) **[U]** | **dasselbe** Release-Artefakt, das auf staging abgenommen wurde **[U]** |
| Was löst ein Deployment aus? | man selbst (`start-local.sh`) **[U]** | ein Release (Tag `v*`) **[U]** | manuelle Promotion eines abgenommenen Releases **[U, ab Auftrag 324-3 mit Freigabe]** |
| Debug-Ausgaben, Fehlermeldungen, Log-Level | alles sichtbar, Debug erlaubt | wie prod, damit der Test aussagekräftig ist; Logs für das Team über SSM | keine Debug-Ausgaben, keine internen Infos nach aussen (`server_tokens off`, keine Stacktraces im Browser) **[U]** |
| Daten: welche, Verlust? Backup? | Testdaten, dürfen jederzeit weg | Kopie oder anonymisierte Testdaten, dürfen weg, kein Backup nötig **[K]** | echte Spielstände/Rangliste: dürfen **nicht** verloren gehen, tägliches Backup, Wiederherstellung getestet **[K]**. Heute: Frontend-Dateien versioniert **[U]** |
| Zugriff: wer darf was? | nur man selbst | Team: App, Logs, SSM-Shell; Pipeline: Deploy | alle: nur die App (Port 80). Logs und SSM nur Betrieb; Deploy nur Pipeline nach Freigabe **[K: im Learner Lab ein Konto für alles]** |
| Grösse der Infrastruktur | ein Laptop | so klein wie möglich, aber gleiche Art: t3.micro **[U]** | gleiche Art, Grösse konfigurierbar (`instance_type` pro Umgebung) **[U]**, bei Last grösser oder mehrere Instanzen **[K]** |
| Darf jederzeit abgebaut werden? | ja | ja, wird z. B. für den Isolationstest abgebaut **[U]** | nein: `prevent_destroy` und Termination Protection **[U]** |
| Woran erkennt man die Umgebung? | `localhost`, kein S3 | Hinweis **STAGING** im Frontend (aus `config.js`), Namen und Tags `Environment = staging` **[U]** | kein Hinweis im Frontend, Namen `tictactest-prod-…`, Tag `Environment = prod` **[U]** |
| *eigene:* Wie wird die Infrastruktur verwaltet? | Docker Compose | OpenTofu, State `tictactest/staging/…` **[U]** | OpenTofu, **eigener** State `tictactest/prod/…` **[U]** |
| *eigene:* Konfiguration der Pipeline | – | GitHub Environment `staging` (Variables) **[U]** | GitHub Environment `prod` mit Required reviewers und nur `main`/`v*` **[U]** |
| *eigene:* Kosten / Laufzeit | keine | nur laufen lassen, wenn daran gearbeitet wird **[U]** | läuft immer (im Learner Lab: nur während der Session) **[K]** |
| *eigene:* Überwachung | – | Prüfung nach dem Deployment | Prüfung nach dem Deployment **[U]**, dazu Uptime-Check und Alarm (CloudWatch) **[K]** |

**Daten, falls TicTacTest Spielstände speichern würde:** Die Rangliste läge in einer
Datenbank pro Umgebung (nie geteilt). prod: Backup vor jedem Deployment und täglich,
Migrationen rückwärtskompatibel (Szenario D). staging: wird aus einem anonymisierten
prod-Backup befüllt, damit Migrationen mit realistischen Daten getestet werden.

### 2.1 Was muss auf staging und prod gleich sein?

| gleich | warum |
|---|---|
| **Artefakt** (Jar und Zip desselben Releases, Byte für Byte) | sonst wurde etwas anderes getestet als ausgeliefert (*build once, deploy many*) |
| Betriebssystem (gleiches AMI), Java-Version (Corretto 25.0.5), ttyd 1.7.7, nginx 1.30.6 | Fehler hängen oft an Versionen. Alles steht im **gemeinsamen** Modul, nicht pro Umgebung |
| Aufbau: nginx → ttyd → Jar, systemd-Unit, `tictactest-deploy`, Security-Group-Regeln | das Deployment wird auf staging geprüft, also muss es auf prod gleich ablaufen |
| Deploy-Skripte und Workflow | ein Deploy-Job, nur `environment:` ist anders |

### 2.2 Was darf oder muss sich unterscheiden?

| verschieden | Quelle |
|---|---|
| Namen, Tags, Bucket-Suffix, Instanz-ID, IP, URLs | **Infrastruktur** (pro Umgebung neu erzeugt) |
| URL der Web-Konsole im Frontend, Hinweis STAGING | **Konfiguration** (`config.js`, von OpenTofu geschrieben) |
| Instanztyp, `max_players` | **Konfiguration** der Umgebung (Variable im Root-Modul) |
| Schutz vor Löschen, Versionierung der Frontend-Dateien | **Infrastruktur**, eingeschaltet über eine Variable |
| welche Version gerade läuft | **Deployment** (staging ist prod oft voraus) |

Aus dem **Artefakt** kommt kein Unterschied: es gibt kein „prod-Jar“.

### 2.3 Wie testet niemand aus Versehen auf prod?

- Das Frontend von staging zeigt gross **STAGING** (aus `config.js`), prod zeigt nichts.
- Verschiedene Adressen (Bucket-Namen mit `prod` im Namen).
- Kein Skript hat einen Default. `deploy/*.sh` und `infra/update-github-env.sh` brauchen die
  Umgebung ausdrücklich, und `tofu` läuft in `infra/envs/<umgebung>` mit eigenem State.
- In der Pipeline gibt es nur Werte aus dem gewählten Environment. Repository-Variablen für
  die Ziele gibt es nicht mehr.
- prod ist gegen `destroy` gesperrt (`prevent_destroy`, Termination Protection).

### 2.4 Vergleich mit einer anderen Gruppe

> *Nach dem Vergleich ergänzen: Wo hat die andere Gruppe anders entschieden, welche Zeilen
> haben wir übernommen?*

---

## 3. Szenarien

Ausgangslage aller Szenarien: Releases bis `v1.2.0` sind auf staging und prod.

### Szenario A – Normale Promotion

| Schritt | `main` | dev | staging | prod |
|---|---|---|---|---|
| Ausgangslage | v1.2.0 + 3 Commits | lokal | v1.2.0 | v1.2.0 |
| Tag `v1.3.0` auf `main` → Release | v1.3.0 | lokal | **v1.3.0** (automatisch) | v1.2.0 |
| Abnahme auf staging ✅ | v1.3.0 | lokal | v1.3.0 | v1.2.0 |
| Promotion (manuell) | v1.3.0 | lokal | v1.3.0 | **v1.3.0** |

- **Artefakt:** Jar und Frontend-Zip des GitHub Releases `v1.3.0`. Für prod wird **nicht**
  neu gebaut. Ein neuer Build könnte sich unterscheiden (Abhängigkeiten, Zeitstempel,
  inzwischen geänderter `main`), und dann wäre nicht mehr das abgenommene Artefakt in prod.
- **Auslöser:** Push auf `main` → nur CI. Tag `v*` → Release und Deployment nach staging.
  Manueller Knopf (Workflow mit Tag und Freigabe) → prod.
- **Entscheidungspunkte** (◆ im Diagramm in Kapitel 4): ① PR darf auf `main` (CI,
  Coverage-Gate), ② Tag setzen = Entscheid für einen Release, ③ Deployment auf staging
  erfolgreich (Versionsprüfung), ④ Abnahme auf staging, ⑤ Freigabe für prod, ⑥ Prüfung
  nach dem Deployment auf prod. Was dort geprüft wird und wer entscheidet:
  Promotion-Bedingungen im Testkonzept (Auftrag 450-1).

### Szenario B – Abgelehnter Release

| Schritt | `main` | staging | prod |
|---|---|---|---|
| Ausgangslage | v1.2.0 | v1.2.0 | v1.2.0 |
| `v1.3.0` (nur Backend) | v1.3.0 | **v1.3.0** | v1.2.0 |
| Abnahme ❌, Korrektur auf `main` | v1.3.0 + Fix | v1.3.0 | v1.2.0 |
| `v1.4.0` (Frontend + Fix) | v1.4.0 | **v1.4.0** | v1.2.0 |
| Abnahme ✅, Promotion | v1.4.0 | v1.4.0 | **v1.4.0** |

- **Nach prod muss beides:** Auf prod läuft das Backend von `v1.2.0`. `v1.4.0` enthält die
  Backend-Änderung aus `v1.3.0` samt Korrektur, sie war nie auf prod.
- **Vergleich mit dem vorherigen Tag funktioniert nicht mehr:** Er vergleicht `v1.4.0` mit
  `v1.3.0` und meldet „nur Frontend“. Auf prod würde das korrigierte Backend fehlen, prod
  hätte Backend 1.2.0 und Frontend 1.4.0. Verglichen werden muss mit der **Version, die in
  der Zielumgebung läuft**: Backend mit `GET /version`, Frontend mit `version.json`
  (oder `state/backend-version` in S3). Diff `v1.2.0..v1.4.0` → Backend und Frontend.
  Für staging stimmt der heutige Vergleich zufällig, weil staging jeden Release bekommt.
  Umgesetzt wird das in Auftrag 324-3.

### Szenario C – Hotfix

| Schritt | `main` | `hotfix/v1.2.x` | staging | prod |
|---|---|---|---|---|
| Ausgangslage | v1.3.0 + Commits für v1.4.0 | – | v1.3.0 (in Abnahme) | v1.2.0 |
| Fehler gemeldet, Branch vom Tag `v1.2.0` | unverändert | v1.2.0 | v1.3.0 | v1.2.0 |
| Fix per PR auf den Hotfix-Branch, Tag `v1.2.1` | unverändert | **v1.2.1** | **v1.2.1** (Release deployt automatisch) | v1.2.0 |
| Hotfix auf staging geprüft, Promotion | unverändert | v1.2.1 | v1.2.1 | **v1.2.1** |
| Fix per Cherry-Pick-PR nach `main` | v1.3.0 + Commits + **Fix** | – | v1.2.1 | v1.2.1 |
| Cherry-Pick auf `hotfix/v1.3.x` (vom Tag `v1.3.0`), Tag `v1.3.1` | unverändert | `hotfix/v1.3.x`: **v1.3.1** | **v1.3.1** (Abnahme beginnt neu) | v1.2.1 |
| `v1.3.1` abgenommen, Promotion | … | – | v1.3.1 | **v1.3.1** |

```mermaid
gitGraph
    commit id: "…"
    commit id: "Release 1.2" tag: "v1.2.0"
    branch hotfix/v1.2.x
    checkout main
    commit id: "Feature A"
    commit id: "Release 1.3" tag: "v1.3.0"
    branch hotfix/v1.3.x
    checkout main
    commit id: "WIP 1.4 a"
    checkout hotfix/v1.2.x
    commit id: "Fix Absturz" tag: "v1.2.1"
    checkout main
    commit id: "WIP 1.4 b"
    commit id: "Fix (cherry-pick)"
    checkout hotfix/v1.3.x
    commit id: "Fix (cherry-pick) " tag: "v1.3.1"
    checkout main
    commit id: "WIP 1.4 c"
```

`v1.3.1` kann nicht auf `main` getaggt werden, denn dort liegen schon die unfertigen
Commits für `v1.4.0`. Darum gibt es den Branch `hotfix/v1.3.x` vom Tag `v1.3.0`. Ist `main`
seit `v1.3.0` unverändert (der Normalfall bei kurzer Abnahme), reicht der Cherry-Pick auf
`main` und der Tag dort.

1. **Von welchem Stand aus?** Vom Tag, der auf prod läuft: `git switch -c hotfix/v1.2.x v1.2.0`.
   Ein Fix auf `main` mit neuem Release würde `v1.3.0` (noch nicht abgenommen) und die
   unfertigen Commits für `v1.4.0` mit nach prod nehmen, also genau das, was nicht nach prod darf.
2. **Version:** `v1.2.1`, PATCH-Erhöhung von dem Stand, der korrigiert wird. Der Tag kommt
   auf den Commit im Hotfix-Branch (nicht auf `main`).
3. **Wo testen?**

   | Möglichkeit | Vorteil | Nachteil |
   |---|---|---|
   | **staging vorübergehend mit `v1.2.1` belegen** – gewählt | gleiche Umgebung wie immer, kein zusätzlicher Aufwand und keine Kosten | Abnahme von `v1.3.0` wird unterbrochen, staging muss danach wieder auf den neuen Stand (`v1.3.1`) |
   | eigene kurzlebige Hotfix-Umgebung (`tofu` mit dritter Umgebung) | `v1.3.0` bleibt ungestört | Aufbau dauert, kostet, die Umgebung ist selbst noch ungeprüft |
   | nur lokal / CI testen | am schnellsten | keine Prüfung des Deployments, Risiko wie ohne staging |

   Danach bekommt staging `v1.3.1` (= `v1.3.0` + Fix), die Abnahme beginnt dort neu.
4. **Zurück nach `main`:** Cherry-Pick des Fix-Commits in einen Branch von `main`, PR mit
   den normalen Checks. **Vergessen:** Die nächste Promotion (`v1.3.0` oder `v1.4.0`)
   bringt den Fehler auf prod zurück (Regression), denn `main` hatte den Fix nie.
5. **Fix in den nächsten Release:** `v1.3.0` darf **ohne** den Fix nicht mehr nach prod,
   das wäre ein Rückschritt gegenüber `v1.2.1`. Stattdessen `v1.3.1` mit Fix (siehe Graph).
   Ein Test, der den Fehler reproduziert, kommt mit dem Fix und verhindert, dass er wiederkommt.
6. **Vermutungen: Was im Release-Prozess setzt voraus, dass jeder Tag auf `main` liegt?**
   (geprüft in Auftrag 324-3, Ergebnis in [deployment.md](deployment.md), Teil D)
   - `release.yml` startet bei jedem Tag `v*`, auch auf einem Hotfix-Branch, und deployt
     automatisch nach staging. Das ist hier gewollt.
   - Änderungserkennung: `git describe … "$TAG^"` findet für `v1.2.1` den Tag `v1.2.0`,
     stimmt also. Für den nächsten Tag auf `main` findet es aber `v1.3.0`, nicht `v1.2.1`.
     Mit dem Vergleich zur laufenden Version (Szenario B) ist das egal.
   - GitHub markiert vermutlich den zuletzt erstellten Release `v1.2.1` als **„Latest“**,
     obwohl `v1.3.0` neuer ist. Lösung: `gh release create --latest=false` für Hotfixes.
   - `--generate-notes` vergleicht mit dem vorherigen Release und könnte für `v1.2.1`
     Commits von `main` aufzählen.
   - `CHANGELOG.md` auf `main` kennt `v1.2.1` nicht, der Abschnitt muss mit dem Cherry-Pick
     nach `main`.
   - CI läuft auf jedem Branch (`branches-ignore: [gh-pages]`), auch auf `hotfix/*`. Die
     Branch-Regeln (PR, Checks) gelten aber nur für `main`, also braucht der Hotfix-Branch
     eigene Regeln.

**Vorgehen verglichen:**

| Vorgehen | Idee | für uns |
|---|---|---|
| **GitFlow** | `develop`, `release/*`, `hotfix/*`, `main` nur mit Releases | schwer für ein kleines Team, viele langlebige Branches, Merges in zwei Richtungen |
| **Trunk-based + Hotfix-Branch vom Tag** – gewählt | alles über kurze PRs auf `main`, Releases sind Tags auf `main`. Nur für einen Hotfix ein Branch vom produktiven Tag, Fix per Cherry-Pick zurück | passt zu unserem Ablauf (geschützter `main`, Tags), der Ausnahmefall bleibt die Ausnahme |
| **Fix forward** | Fehler auf `main` beheben und den nächsten Release schnell nach prod bringen | nur, wenn `main` releasebereit ist. In Szenario C nicht der Fall |

### Szenario D – Rollback oder Hotfix?

| Schritt | staging | prod |
|---|---|---|
| Ausgangslage | v1.4.0 | v1.3.1 |
| Promotion `v1.4.0` | v1.4.0 | **v1.4.0** – Fehler |
| **Rollback** | v1.4.0 | **v1.3.1** |
| Fix als `v1.4.1` über staging | **v1.4.1** | v1.3.1 |
| Promotion | v1.4.1 | **v1.4.1** |

- **Rollback genügt**, wenn die vorherige Version den Fehler nicht hat und nichts
  Unumkehrbares passiert ist (keine Datenänderung): Erst Rollback, dann in Ruhe als
  `v1.4.1` korrigieren. **Hotfix nötig**, wenn der Fehler schon in `v1.3.x` steckt, die
  Daten sich geändert haben oder ein Zurückgehen ein anderes Problem (z. B. eine
  Sicherheitslücke) wieder öffnen würde.
- **Schneller und weniger riskant ist der Rollback:** Das Artefakt existiert, war auf
  prod und ist geprüft, ein Deployment dauert Sekunden. Ein Hotfix braucht Code, Build,
  Test und Abnahme, und er ist neu und ungeprüft.
- **Technisch:** *Actions → Deploy → Run workflow*, Tag `v1.3.1`, Umgebung `prod`,
  Backend und Frontend angehakt (beides als Standard). Das deployt die Assets des alten
  Releases, nichts wird gebaut, und die Prüfung meldet `1.3.1`. Die Änderungserkennung wird
  beim Rollback nicht benutzt. Beim nächsten Release würde „seit dem vorherigen Tag“ aber
  falsch vergleichen (`v1.4.1` gegen `v1.4.0`, obwohl `v1.3.1` läuft). Der Vergleich mit
  der laufenden Version (Szenario B) behebt das.
- **Mit gespeicherten Spielständen:** Hat `v1.4.0` das Datenformat geändert, kann `v1.3.1`
  die neuen Daten nicht lesen, ein Rollback zerstört oder verliert sie. Darum: Migrationen
  rückwärtskompatibel in zwei Schritten (*expand/contract*: erst neue Felder zusätzlich,
  alte erst einen Release später entfernen), Backup vor jeder Promotion. Ist das nicht
  möglich, geht nur der Hotfix nach vorne.

---

## 4. Unser Ablauf (verbindlich)

### 4.1 Promotion

```mermaid
flowchart LR
    DEV[dev<br/>lokaler Build] -->|PR| G1{① CI +<br/>Coverage-Gate}
    G1 -->|grün, Merge| M[main]
    M --> G2{② Tag vX.Y.Z<br/>setzen?}
    G2 -->|ja| R[release.yml:<br/>Jar + Zip<br/>einmal gebaut]
    R -->|automatisch| S[staging]
    S --> G3{③ Versions-<br/>prüfung}
    G3 -->|ok| G4{④ Abnahme<br/>auf staging}
    G4 -->|abgelehnt| DEV
    G4 -->|ok| G5{⑤ Freigabe<br/>prod}
    G5 -->|manuell,<br/>gleiches Artefakt| P[prod]
    P --> G6{⑥ Prüfung<br/>nach Deploy}
    G6 -->|Fehler| RB[Rollback auf<br/>vorherigen Tag]
```

Die Promotion-Bedingungen an den Punkten ①–⑥ (was geprüft wird, wer freigibt) legt das
Testkonzept fest ([TESTKONZEPT.md](TESTKONZEPT.md), Kapitel 12). Umgesetzt in der Pipeline
ist die Promotion seit Auftrag 324-3: [deployment.md](deployment.md), Teil D.

### 4.2 Branching und Tagging

- Entwickelt wird auf kurzen Branches, nach `main` nur per PR mit grünen Checks.
- **Releases** sind Tags `vX.Y.Z` auf einem Merge-Commit von `main` ([RELEASE.md](../RELEASE.md)).
- **Hotfix-Branch:** `hotfix/vX.Y.x`, erstellt vom Tag, der auf prod läuft. Fix per PR
  auf diesen Branch, Tag `vX.Y.(Z+1)` auf dem Hotfix-Branch.
- **Zurück nach `main`:** sofort nach dem Hotfix ein Cherry-Pick-PR auf `main`
  (`git cherry-pick -x`, damit der Ursprung im Commit steht), inklusive Test und Changelog.
- Ein Tag wird nie verschoben, ein Release nie überschrieben.

### 4.3 Hotfix-Weg

```mermaid
flowchart TD
    E[Fehlermeldung von prod] --> V{Rollback auf<br/>vorherige Version<br/>möglich?}
    V -->|ja| RB[Rollback, dann normaler<br/>Fix über main]
    V -->|nein| B[git switch -c hotfix/v1.2.x v1.2.0]
    B --> F[Fix + Test per PR<br/>auf hotfix/v1.2.x]
    F --> T[Tag v1.2.1 → Release]
    T --> S[staging: v1.2.1<br/>automatisch deployt]
    S --> A{Abnahme}
    A -->|ok| P[Promotion v1.2.1 → prod]
    A -->|nicht ok| F
    P --> C[Cherry-Pick-PR nach main]
    C --> N[nächster Release v1.3.1 /<br/>v1.4.0 enthält den Fix]
    N --> S2[staging wieder auf<br/>aktuellem Stand]
```

### 4.4 Rollback

- **Wohin:** auf den Release, der vorher auf der Umgebung lief und dort funktioniert hat,
  pro Umgebung (prod zuerst).
- **Wie:** Workflow *Deploy* mit dem alten Tag und der Umgebung, Backend und Frontend.
  Nichts wird gebaut, nichts an der Infrastruktur geändert (kein `tofu apply`).
- **Automatisch** bricht das Backend-Deployment ab, wenn der Smoke-Test auf der Instanz
  scheitert. Die laufende Version bleibt dann stehen (schon umgesetzt, siehe deployment.md).
- Danach: Ursache beheben, neuer Release über staging. Der zurückgezogene Release wird in
  den Release Notes als fehlerhaft markiert, aber nicht gelöscht.

---

# Teil II – Aus einer Umgebung werden zwei (Auftrag 324-2)

```
infra/
├── modules/tictactest/      die Ressourcen, nur einmal beschrieben
│   ├── main.tf              Instanz, EIP, Security Group, Buckets, config.js
│   ├── variables.tf         environment, instance_type, protect, …
│   ├── outputs.tf
│   └── cloud-init.yaml.tftpl
├── envs/
│   ├── staging/main.tf      Backend-Key tictactest/staging/…, Tags, Modulaufruf
│   └── prod/main.tf         Backend-Key tictactest/prod/…, Tags, Modulaufruf mit Schutz
└── update-github-env.sh     Outputs → GitHub Environment
```

## II.1 Ansatz

| | Modul + Verzeichnis pro Umgebung | ein Root-Modul + `.tfvars` | Workspaces |
|---|---|---|---|
| Aufruf | `cd infra/envs/prod && tofu apply` | `tofu apply -var-file=prod.tfvars` | `tofu workspace select prod && tofu apply` |
| State | eigener Key pro Verzeichnis, fest im Code | **ein** Key für alle, ausser man gibt beim `init` jedes Mal `-backend-config` mit; sonst überschreibt prod den State von staging | pro Workspace getrennt (`env:/prod/…`), gleicher Code |
| Unterschiede pro Umgebung | Variablen im Root-Modul, sichtbar im Repo | Variablen in der `.tfvars`-Datei | nur über `terraform.workspace` im Code (`workspace == "prod" ? … : …`) |
| `tofu destroy` in der falschen Umgebung | nur, wenn man im falschen **Verzeichnis** steht. Der Pfad steht im Prompt, und prod ist zusätzlich durch `prevent_destroy` gesperrt | `-var-file=staging.tfvars` mit dem State von prod: OpenTofu plant prod **um**, statt staging zu löschen. Mit falschem `-var-file` beim `destroy` geht genau das falsche weg | der gewählte Workspace ist **unsichtbar** (man sieht ihn nur mit `tofu workspace show`). Ein vergessenes `select` löscht die falsche Umgebung, der Befehl sieht genau gleich aus |
| bestehende Umgebung übernehmen | State auf neuen Key kopieren, Adressen ändern sich (`aws_instance.web` → `module.tictactest.aws_instance.web`): **`moved`-Blöcke** | einfach: Adressen bleiben, State bleibt (wird zu staging) | State nach `env:/staging/…` kopieren (`tofu workspace new staging` + `state push`), Adressen bleiben |
| Schutz nur für prod (`prevent_destroy`) | ja: `prevent_destroy = var.protect`, prod setzt `true` | ja, über die Variable | nur mit `terraform.workspace == "prod"`, die Bedingung steckt dann im gemeinsamen Code |

**Entscheid: Modul + ein Verzeichnis pro Umgebung.** Die Umgebung steht im Pfad, nicht in
einem Zustand der Shell (Workspace) oder einem Parameter, den man vergessen kann
(`-var-file`). Jede Umgebung hat ihren State-Key fest im Code, ein Verwechseln des States
ist ausgeschlossen. Was sich unterscheidet, ist an einer Stelle lesbar (`envs/prod/main.tf`).
Der höhere Aufwand beim Übernehmen (State kopieren, `moved`-Blöcke) fällt einmal an.

## II.2 Bestehende Umgebung wird staging

Ziel: Instanz und Buckets bleiben, URL von Web-Konsole und Frontend gleich.

**Vorgehen (02.12.2026):**

1. **State sichern:** `aws s3 cp s3://tictactest-tfstate-471112545731/tictactest/terraform.tfstate infra/envs/staging/pre-split-2026-12-02.tfstate.backup`
   (lokal, durch `.gitignore` ausgeschlossen; der State-Bucket ist zusätzlich versioniert).
2. **Code umbauen:** `infra/*.tf` → `infra/modules/tictactest/` (`git mv`, damit die
   Geschichte erhalten bleibt). Neu: `infra/envs/staging/main.tf` mit Backend-Key
   `tictactest/staging/terraform.tfstate` und 13 `moved`-Blöcken:
   ```hcl
   moved {
     from = aws_instance.web
     to   = module.tictactest.aws_instance.web
   }
   ```
   `moved` statt `tofu state mv`: Die Verschiebung steht im Code, im Review sichtbar, und
   `tofu plan` zeigt sie an, bevor etwas passiert. `state mv` verändert den State sofort
   und hinterlässt keine Spur im Repository.
3. **State auf den neuen Key kopieren:** `aws s3 cp …/tictactest/terraform.tfstate …/tictactest/staging/terraform.tfstate`, dann `tofu init` in `infra/envs/staging`.
4. **`tofu plan` prüfen:**

   | Ressource | Plan | Grund |
   |---|---|---|
   | Instanz `i-0322d374f2896055e` | **in-place** | Tag `Name` → `tictactest-staging-web`, Tag `Environment = staging`, neue Security Group |
   | Elastic IP | **in-place** | Tags. Adresse bleibt, also bleibt die URL der Web-Konsole |
   | Buckets, Public Access Blocks, Policy, Website, `random_id` | **nur verschoben** (`has moved to module.tictactest…`) | Namen unverändert (`tictactest-*-c42148c2098d`) |
   | `config.js` | **in-place** | neu `environment: "staging"` für den Hinweis im Frontend |
   | **Security Group** + 2 Regeln | **ersetzt** | neue Beschreibung und Name mit Umgebung (`name_prefix = "tictactest-staging-web-"`) |
   | Bucket-Tags (2 × `terraform_data`) | **neu** | Tags `Project`/`Environment` für die per CLI angelegten Buckets |

   `Plan: 5 to add, 3 to change, 3 to destroy.` – keine Instanz, kein Bucket wird ersetzt.
5. **`tofu apply`**, danach erneut `tofu plan`: `No changes.`, `/version` = `1.6.0`, gleiche URL.
6. Alten State-Key gelöscht (versioniert, also wiederherstellbar), damit niemand mehr mit
   dem alten Pfad arbeitet.

**Wo nehmen wir eine Neuerstellung in Kauf?**

- **Security Group: ja.** Sie hat keinen Zustand und keine Adresse nach aussen. Mit
  `create_before_destroy` entsteht erst die neue Gruppe, die Instanz wird in-place
  umgehängt, dann wird die alte gelöscht. Die Regeln werden ersetzt, also war Port 80 für
  wenige Sekunden zu. Für staging akzeptabel, so heissen alle Gruppen gleich
  (`tictactest-<umgebung>-web-…`).
- **Buckets: nein.** Neuer Name heisst neuer, leerer Bucket und neue Frontend-URL.
  Für die Übernahme behielt staging deshalb die alten Namen (`bucket_prefix = "tictactest"`)
  und bekam die Umgebung als **Tag**. Beim Isolationstest (II.3) wurde staging ohnehin neu
  aufgebaut, die URL änderte sich also sowieso. Seither heissen auch die Buckets von
  staging `tictactest-staging-*`, Variable und `moved`-Blöcke sind entfernt (ihr Zweck,
  die Übernahme, ist erledigt; sie stehen in der Git-Geschichte).
- **Instanz: nein**, obwohl sie dank Elastic IP und `state/backend-version` ohne
  Datenverlust ersetzt werden könnte. cloud-init (`user_data`) bleibt deshalb unverändert.

**Problem beim Apply:** Das Taggen der Buckets mit
`aws s3api put-bucket-tagging --tagging "TagSet=[{…}]"` scheiterte (`Expected: '=',
received: '"'`). `local-exec` läuft unter Windows mit `cmd`, die Anführungszeichen kamen bei
`aws` an. Ohne Anführungszeichen würden auf Linux die geschweiften Klammern von der Shell
zerlegt. Lösung: `aws resourcegroupstaggingapi tag-resources --tags
Project=tictactest,Environment=staging`, ohne Klammern und Anführungszeichen, gleich
auf beiden Plattformen. Die fehlgeschlagenen Ressourcen waren *tainted* und wurden beim
nächsten `apply` neu erstellt.

## II.3 prod aufbauen und Isolation

**Getrennt** ist alles, was eine Umgebung ausmacht:

| | staging | prod |
|---|---|---|
| State | `tictactest/staging/terraform.tfstate` | `tictactest/prod/terraform.tfstate` |
| Namen | `tictactest-staging-web`, `tictactest-staging-{artifacts,frontend}-<suffix>` | `tictactest-prod-web`, `tictactest-prod-{artifacts,frontend}-<suffix>` |
| Tags (alle Ressourcen, auch Buckets) | `Project = tictactest`, `Environment = staging` | `Project = tictactest`, `Environment = prod` |
| GitHub Environment | `staging` | `prod` |

Gemeinsam sind nur das Modul (Code), der State-**Bucket** (verschiedene Keys, eigene
Lock-Dateien) und das Learner-Lab-Konto.

**prod aufgebaut** (`cd infra/envs/prod && tofu init && tofu plan -out=tfplan && tofu apply tfplan`):
`Plan: 16 to add` (eine Ressource mehr als staging: die Versionierung des Frontend-Buckets),
`Apply complete! Resources: 16 added`. Über SSM geprüft: `cloud-init status: done`,
`openjdk 25.0.5`, `ttyd 1.7.7`, nginx aktiv, also gleiche Versionen wie staging.

**Release `v1.6.0` von Hand auf prod deployt** (wie in Web-App-Auftrag 2, gleiche Skripte):

```bash
gh release download v1.6.0 --dir dist
eval "$(tofu -chdir=infra/envs/prod output -raw deploy_env)"
deploy/backend.sh  1.6.0 dist/tictactoe-1.6.0.jar
deploy/frontend.sh 1.6.0 dist/tictactest-frontend-1.6.0.zip
```

Ergebnis: `backend 1.6.0 runs`, `frontend 1.6.0 is delivered`. Ein Deployment erstellt
weiterhin keine Infrastruktur, danach zeigt `tofu plan` auf prod `No changes`.

**Isolation nachgewiesen (02.12.2026):** Ein Skript fragte prod alle 5 s ab (`/version` und
`version.json`), während staging komplett abgebaut und wieder aufgebaut wurde:

| Zeit | staging | prod (258 Abfragen, 09:55:41–10:20:36) |
|---|---|---|
| bis ca. 10:19 | `tofu destroy`: `Destroy complete! Resources: 15 destroyed.` Instanz terminiert, Buckets gelöscht | 1.6.0 / 1.6.0 |
| 10:20:02–10:20:34 | `tofu apply`: `15 added`, neue Instanz `i-0e2d900bcf689647e`, neue Buckets `…-cb946beded2f` | 1.6.0 / 1.6.0 |
| danach | `update-github-env.sh staging`, `v1.6.0` deployt | 1.6.0 / 1.6.0 |

Die einzige fehlgeschlagene Abfrage (09:56:40, Frontend) war absichtlich: der Test der
Wiederherstellung (II.5), lange vor dem Abbau. `tofu plan` auf prod nach dem Neuaufbau von
staging: `No changes.`

## II.4 GitHub Environments

Konzept (welche Werte Variable, Secret oder gar nicht in GitHub): [deployment.md](deployment.md),
Abschnitt *Ergänzung Auftrag 324-2*. Dort steht auch die Antwort auf die Frage, welche Werte
nach `destroy` + `apply` anzupassen sind.

- Environments `staging` und `prod` mit denselben fünf Variablen, gesetzt von
  [`infra/update-github-env.sh`](../infra/update-github-env.sh).
- [`deploy.yml`](../.github/workflows/deploy.yml): Eingabe `environment`, Job mit
  `environment: { name: …, url: ${{ vars.FRONTEND_URL }} }` (Link unter *Deployments*),
  `concurrency` pro Umgebung.
- [`release.yml`](../.github/workflows/release.yml): ruft `deploy.yml` mit
  `environment: staging` auf. Ein Release landet automatisch auf staging, nie auf prod.
- [`environment-info.yml`](../.github/workflows/environment-info.yml): *Run workflow* mit
  Auswahl der Umgebung, gibt nur die Variablen aus (keine Secrets, nur „vorhanden: ja/nein“).

## II.5 Unterschiede zwischen staging und prod (optional, umgesetzt)

| Anforderung aus der Matrix | Umsetzung | geprüft |
|---|---|---|
| prod kann nicht versehentlich gelöscht werden | `protect = true`: `prevent_destroy` auf Instanz, EIP und Buckets, dazu `disable_api_termination` (Termination Protection in AWS, gilt auch für Konsole und CLI) | `tofu plan -destroy` auf prod: `Error: Resource instance cannot be destroyed … has prevent_destroy set`. `DisableApiTermination = true` |
| Frontend-Dateien auf prod wiederherstellbar | `frontend_versioning = true` → `aws_s3_bucket_versioning` | `version.json` gelöscht → HTTP 404 → alte Version mit `copy-object …?versionId=…` zurückkopiert → wieder `1.6.0` |
| staging zeigt „STAGING“ | `show_environment = true` schreibt `environment: "staging"` in `config.js`, prod `null`. Das **Artefakt** ist gleich, `app.js` zeigt den Hinweis nur, wenn die Konfiguration ihn setzt (lokal: `dev`) | `config.js` beider Umgebungen. Sichtbar ab dem ersten Release mit dem neuen `app.js` |
| Instanzgrösse pro Umgebung | `instance_type` im Root-Modul (beide `t3.micro`, *parity*) | – |
| kein SSH von aussen auf prod | gilt für **beide** Umgebungen: kein Port 22, Deployment über SSM | Security Group: nur 80 ein, 443 aus |
| keine Debug-Ausgaben auf prod | gilt für beide: `server_tokens off`, keine Konfiguration mit Debug | – |

**`prevent_destroy` nur für prod – geht das mit unserem Ansatz?** Ja, aber nur dank
OpenTofu: `prevent_destroy = var.protect` im **gemeinsamen** Modul, prod übergibt `true`.
Terraform verlangt in `lifecycle` (nach unserer Recherche) einen festen Wert. Dort ginge es mit einem Modul nur über
zwei Kopien der Ressource (`count`), also Copy-Paste. Geprüft mit OpenTofu 1.13.1. Die
Termination Protection ist zusätzlich unabhängig von OpenTofu.
