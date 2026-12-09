# Deployment – TicTacTest in der Cloud (Aufträge 2, 3 und 324-3)

**Spielen (prod):** <http://tictactest-prod-frontend-af4d87553477.s3-website-us-east-1.amazonaws.com/> · **staging:** <http://tictactest-staging-frontend-cb946beded2f.s3-website-us-east-1.amazonaws.com/>

Umgebungen staging und prod, Umbau der Infrastruktur und GitHub Environments: [environments.md](environments.md) (Aufträge 324-1 und 324-2). Seither liegt die Infrastruktur unter [`infra/modules/tictactest`](../infra/modules/tictactest/) (früher `infra/`), aufgerufen aus `infra/envs/staging` und `infra/envs/prod`; `deploy/github-vars.sh` heisst jetzt [`infra/update-github-env.sh <umgebung>`](../infra/update-github-env.sh). Die Abschnitte unten beschreiben den Stand der Aufträge 2 und 3.

**Seit Auftrag 324-3** (Teil D unten): Releases gehen automatisch nur nach staging, nach prod nur per Promotion mit Gates und Freigabe. Die Änderungserkennung vergleicht mit der Version, die in der Zielumgebung läuft. Den Job `changes` aus Teil B gibt es nicht mehr, er steckt jetzt in `deploy.yml`.

Web-Konsole und Frontend: siehe [webkonsole.md](webkonsole.md) (Auftrag 1).

```mermaid
flowchart LR
    subgraph GH [GitHub]
        T[Tag v*] --> R[release.yml<br/>Jar + Frontend-Zip]
        R --> C{changes<br/>seit vorherigem Tag}
        C -->|Backend| D[deploy.yml]
        C -->|Frontend| D
        M[Run workflow<br/>Tag wählen] --> D
    end
    subgraph AWS [AWS Learner Lab, us-east-1]
        A[(S3 artifacts<br/>privat)]
        F[(S3 frontend<br/>Static Website)]
        subgraph EC2 [EC2 t3.micro, Elastic IP]
            N[nginx :80] --> TT[ttyd] --> J[java -jar]
            N --> V[/version/]
        end
    end
    D -->|1. Jar| A
    D -->|2. SSM: tictactest-deploy| EC2
    EC2 -->|Instance Profile| A
    D -->|sync, ohne config.js| F
    TF[tofu apply<br/>lokal] -.->|Infrastruktur, config.js| AWS
    B[Browser] --> F
    B -->|iframe, /version| N
```

---

## Teil A – Infrastruktur (Auftrag 2)

### Infrastruktur und Applikation getrennt

| | Wer | Wann |
|---|---|---|
| **wohin und wie**: Instanz, Java, ttyd, nginx, systemd-Unit, Deploy-Befehl, Buckets, Frontend-Hosting, `config.js` | OpenTofu ([`infra/`](../infra/)), **nur lokal** `tofu apply` | selten, bei Änderungen an der Infrastruktur |
| **welche Version**: Jar und Frontend eines Releases | Deployment ([`deploy/`](../deploy/), [`deploy.yml`](../.github/workflows/deploy.yml)) | bei jedem Release, Rollback |

Das Jar kommt **nicht** über `user_data`. Stünde dort `curl …/v1.2.0/tictactoe.jar`, bräuchte
jede neue Version eine Änderung an `user_data`. Mit `user_data_replace_on_change = true`
hiesse das: jedes Release eine neue Instanz. Ohne diese Option wird geänderte `user_data`
gar nicht mehr ausgeführt (cloud-init läuft nur beim ersten Start), die neue Version käme
nie an. Beides ist falsch. `user_data` richtet hier nur die Laufzeitumgebung ein.

### Ressourcen

| Ressource | Zweck |
|---|---|
| `aws_instance.web` | t3.micro, Amazon Linux 2023, `LabInstanceProfile`, IMDSv2 |
| `aws_eip.web` | feste Adresse, überlebt Stop/Start der Session und eine ersetzte Instanz |
| `aws_security_group.web` + Regeln | siehe unten |
| `terraform_data.artifact_bucket` + Public Access Block | privater Bucket für die Release-Jars und den Stand `state/backend-version` |
| `terraform_data.frontend_bucket` + Public Access Block, Policy, Website | öffentliches Frontend (S3 Static Website) |
| `aws_s3_object.frontend_config` | `config.js` mit der URL der Web-Konsole |
| `data.aws_iam_instance_profile.lab` | vorhandenes Profil, eigene IAM-Rollen sind im Learner Lab verboten |

**Einrichtung beim ersten Start** ([`cloud-init.yaml.tftpl`](../infra/modules/tictactest/cloud-init.yaml.tftpl)):

- `java-25-amazon-corretto-headless-25.0.5.0.10` und `nginx-1.30.6` mit **fester Version**.
  Das Repository von Amazon Linux 2023 ist an das AMI gebunden (`ignore_changes = [ami]`).
- **ttyd 1.7.7** ist nicht im Repository: statisches Binary von GitHub, geprüft mit
  `sha256sum --check` gegen die Prüfsumme in `main.tf`. Stimmt sie nicht, bricht
  cloud-init ab.
- systemd-Unit `tictactest.service`: startet beim Booten, `Restart=always`, läuft als
  `tictactest` (kein root, keine Shell), `NoNewPrivileges`, `ProtectSystem=strict`.
- `/usr/local/bin/tictactest-deploy <version>`: der einzige Weg, eine Version zu
  installieren (siehe Teil B).

Geprüft über SSM nach dem `apply`: `cloud-init status: done`, `openjdk 25.0.5`,
`ttyd 1.7.7`, nginx aktiv, Dienst aktiviert.

**Security Group:**

| Regel | Begründung |
|---|---|
| eingehend TCP 80 von überall | das Spiel und `/version`, für alle Besucher |
| ausgehend TCP 443 | S3 (Jar holen), SSM-Agent, Paket-Repository, ttyd-Download |
| *kein* SSH (22) | Das Deployment läuft über SSM: kein offener Port, kein Schlüssel, der verloren gehen kann |
| *kein* 7681 | ttyd lauscht nur auf `localhost`, nur nginx ist erreichbar |

DNS, NTP und der Metadaten-Dienst filtert eine Security Group nicht.

### Wie kommt das Jar auf die Instanz? – S3 + SSM

| Variante | Bewertung |
|---|---|
| Instanz lädt vom GitHub Release | Ist das Repository privat, braucht die Instanz ein GitHub-Token, ein Secret auf dem Server. |
| SSH/scp von aussen | Port 22 muss für alle GitHub-Runner offen sein (keine festen IPs), privater Schlüssel als Secret. |
| **privater S3-Bucket + SSM** – gewählt | Die Pipeline lädt das Jar in den Bucket und schickt mit `aws ssm send-command` den Befehl `tictactest-deploy 1.2.0`. Die Instanz holt das Jar mit dem **Instance Profile**. Es gibt keine Keys auf der Instanz, keinen offenen Port und kein zusätzliches Secret, denn die AWS-Credentials braucht die Pipeline ohnehin. SSM protokolliert jeden Befehl. |

**Welche Version nach einem Neustart?** `tictactest-deploy` legt jede Version in
`/opt/tictactest/releases/<version>/` ab (Jar + `version.txt`) und setzt den Symlink
`/opt/tictactest/current` atomar um. Die Unit startet immer `current/tictactoe.jar`. Die
EBS-Disk bleibt beim Stop erhalten, also läuft nach dem Start dieselbe Version.
Zusätzlich steht die zuletzt deployte Version in `s3://…artifacts…/state/backend-version`:
Eine **neu erstellte** Instanz installiert sie im letzten Schritt von cloud-init selbst.
**Version wechseln** heisst `tictactest-deploy <andere Version>` aufrufen, ohne `apply`.

### Learner-Lab-Besonderheiten

| Einschränkung | Lösung |
|---|---|
| keine eigenen IAM-Rollen | `data "aws_iam_instance_profile" "lab"` → `LabInstanceProfile` (enthält `AmazonSSMManagedInstanceCore` und S3-Rechte) |
| Stop am Ende der Session, neue IP | Elastic IP, Dienst `enabled`, Version auf Disk |
| 1 GB RAM | `-Xmx32m`, `--max-clients 10` (gemessen ~45 MB pro Partie, siehe webkonsole.md) |
| Bucket-Namen global | zufälliger Suffix (`random_id`) statt fester Name |
| **`aws_s3_bucket` scheitert** | Nach dem Anlegen liest der Provider die Object-Lock-Konfiguration. Eine Service Control Policy verbietet `s3:GetBucketObjectLockConfiguration` (403), mit Provider 6 und 5. Die Buckets legt deshalb `terraform_data` mit der AWS CLI an und löscht sie bei `destroy` (`aws s3 rb --force`). Alles andere am Bucket verwaltet der Provider normal. |
| Schulnetz blockiert HTTP auf rohe IPs (403 des Webfilters) | Alle URLs nutzen den DNS-Namen der Elastic IP (`ec2-3-227-73-125.compute-1.amazonaws.com`) |

### Outputs

| Output | vertraulich? |
|---|---|
| `frontend_url`, `web_console_url`, `version_url` | nein, öffentlich |
| `instance_id`, `artifact_bucket`, `frontend_bucket` | nein: ohne AWS-Credentials nutzlos, aber auch nicht zum Verteilen |
| `deploy_env` | nein, die obigen Werte als `export`-Zeilen für ein manuelles Deployment |

Vertraulich sind nur die AWS-Credentials. Sie sind kein Output und liegen nirgends im Repo.
Der **State** in S3 (`tictactest-tfstate-471112545731`, versioniert, Lock per
`use_lockfile`) enthält keine Secrets, ist aber trotzdem nicht öffentlich.

### Einmalig einrichten

```bash
# Credentials: Learner Lab -> AWS Details -> AWS CLI  ->  ~/.aws/credentials
aws s3api create-bucket --bucket tictactest-tfstate-471112545731 --region us-east-1
aws s3api put-bucket-versioning --bucket tictactest-tfstate-471112545731 \
  --versioning-configuration Status=Enabled

cd infra
tofu init
tofu plan -out=tfplan && tofu apply tfplan
cd ..
deploy/github-vars.sh           # Outputs -> GitHub Variables (gh auth login)
```

### Von Hand deployen (Teil 3)

```bash
eval "$(tofu -chdir=infra output -raw deploy_env)"     # INSTANCE_ID, Buckets, URLs
gh release download v1.1.0 --dir dist
deploy/backend.sh  1.1.0 dist/tictactoe-1.1.0.jar
deploy/frontend.sh 1.1.0 dist/tictactest-frontend-1.1.0.zip
```

[`deploy/backend.sh`](../deploy/backend.sh): Jar nach S3 → `aws ssm send-command
tictactest-deploy <version>` → warten → `GET /version` muss genau die Version liefern
(höchstens 2 Minuten). [`deploy/frontend.sh`](../deploy/frontend.sh): Zip entpacken →
`aws s3 sync --delete --exclude config.js` → `version.json` muss die Version liefern,
`config.js` muss noch da sein. **Die Pipeline führt dieselben zwei Skripte aus.**

Ergebnis am 04.11.2026:

| Schritt | Ergebnis |
|---|---|
| `tofu apply` | Instanz, Buckets, `config.js` angelegt |
| **Release A** `v1.1.0` deployt | Backend in 9 s, Frontend ausgeliefert, im Browser spielbar, beide Versionen `1.1.0` |
| **Release B** `v1.2.0` (sichtbare Änderung: Footer) deployt, ohne `apply` | Backend `1.2.0`, Frontend `1.2.0` mit Footer, `config.js` unverändert |
| `tofu plan` nach Release B | **`No changes. Your infrastructure matches the configuration.`** |

Zwei Fehler hat erst dieser Durchlauf gezeigt, beide sind behoben: Der Smoke-Test konnte das
Jar nicht lesen (`mktemp -d` ist nur für root lesbar). Und `s3 sync` übersprang
`version.json`, weil sie bei 1.1.0 und 1.2.0 gleich gross ist und `unzip` das alte
Datum setzt (jetzt `unzip -DD`).

### Robustheit (Teil 4)

| Experiment | Ergebnis |
|---|---|
| **1. Session-Ende** (Instanz gestoppt und gestartet, wie das Learner Lab) | App läuft ohne Zutun wieder, sofort nach `running` erreichbar. **IP gleich** (`54.167.177.48`, Elastic IP), **Version gleich** (`1.2.0`). |
| **2. Einrichtung ändern** (`chmod`-Fix im cloud-init-Template) | `tofu plan`: `aws_instance.web must be replaced`, `user_data … # forces replacement`, `aws_eip.web will be updated in-place`: `1 to add, 1 to change, 1 to destroy`. Die IP bleibt (die EIP wird umgehängt). Die neue Instanz liest `state/backend-version` aus S3 und installiert dieselbe Version selbst. **Ergebnis des `apply`:** neue Instanz (`i-06d5…` → `i-0ae2…`), **IP gleich**, im cloud-init-Log `deployed 1.6.0`, `/version` = `1.6.0`, ohne Deployment. Danach `tofu plan`: *No changes*. Die neue Instanz-ID musste mit `deploy/github-vars.sh` in die GitHub Variables. |
| **3. `tofu destroy` + `tofu apply`** | Neu sind: Elastic IP und damit DNS-Name und URL der Web-Konsole, Instanz-ID, beide Bucket-Namen (neuer Zufallssuffix), Frontend-URL. Die Buckets sind leer, also gibt es auch keine `state/backend-version` mehr. **Bis wieder dieselbe Version läuft:** `deploy/github-vars.sh` (neue Werte in die GitHub Variables), dann *Actions → Deploy → Run workflow* mit dem aktuellen Tag. **In echt durchgespielt** beim Umzug in ein neues Learner Lab, siehe unten. |

### Umzug in ein neues Learner Lab (25.11.2026)

Das alte Lab (Konto `730335265764`) musste durch ein neues ersetzt werden (Konto
`471112545731`). Das entspricht Experiment 3, nur noch härter: Auch der State-Bucket war weg.
Der ganze Wiederaufbau aus dem Repo:

| Schritt | Ergebnis |
|---|---|
| Credentials in `~/.aws/credentials`, `aws sts get-caller-identity` | neues Konto, `LabInstanceProfile` vorhanden |
| State-Bucket `tictactest-tfstate-471112545731` anlegen (siehe oben), Name in [`infra/versions.tf`](../infra/versions.tf) anpassen, `tofu init -reconfigure` | leerer State |
| `tofu plan -out=tfplan` → `tofu apply tfplan` | `13 to add, 0 to change, 0 to destroy`, alles in unter 30 s angelegt |
| `deploy/frontend.sh 1.6.0 …`, `deploy/backend.sh 1.6.0 …` mit den Assets des **bestehenden** Releases `v1.6.0` | Frontend `1.6.0`, Backend `1.6.0`, `state/backend-version` = `1.6.0`, im Browser spielbar |
| `deploy/github-vars.sh`, AWS-Secrets in GitHub erneuern | Pipeline zeigt auf die neue Infrastruktur |

Neu sind alle Namen (Konto, Instanz `i-0322d374f2896055e`, Elastic IP `3.227.73.125`, Buckets
mit Suffix `c42148c2098d`, Frontend-URL). Nichts musste neu gebaut werden: Die Releases auf
GitHub sind die einzige Quelle der Artefakte, die Infrastruktur entsteht vollständig aus
`infra/`.

---

## Teil B – Release-basiertes Deployment (Auftrag 3)

### Secrets-Konzept (Teil 1)

**Welche Zugangsdaten?**

| Wert | Art | Woher | Gültig |
|---|---|---|---|
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | **Secret** | Learner Lab → *AWS Details* → *AWS CLI* | eine Session (~4 h), danach wertlos |
| `GITHUB_TOKEN` | automatisch | GitHub, pro Lauf | ein Workflow-Lauf; `contents: read` im Deploy |
| `INSTANCE_ID`, `ARTIFACT_BUCKET`, `FRONTEND_BUCKET`, `WEB_CONSOLE_URL`, `FRONTEND_URL` | **Variable** (seit 324-2: Environment Variable pro Umgebung, siehe unten) | `tofu output` → `infra/update-github-env.sh` | bis zum nächsten `destroy` |

Es gibt **kein** SSH-Secret und keinen Schlüssel auf der Instanz (SSM + Instance Profile).

**Secrets oder Variables?** *Secrets* sind verschlüsselt, nach dem Speichern nicht mehr lesbar
und werden in Logs als `***` maskiert. Dorthin gehört alles, womit man etwas tun kann.
*Variables* sind lesbar und erscheinen im Log. Dorthin gehören Konfigurationswerte, deren
Kenntnis allein nichts erlaubt: Bucket-Namen, Instanz-ID, URLs.

**Neue Credentials in die Pipeline:** Zu Beginn jeder Lab-Session die drei Werte aus
*AWS Details* in *Settings → Secrets and variables → Actions* ersetzen (oder
`gh secret set AWS_SESSION_TOKEN`). **Release mit abgelaufenen Credentials:** Der Release
selbst wird veröffentlicht, denn er braucht kein AWS. Der Deploy-Job bricht im ersten Schritt
*Check AWS credentials* ab (`aws sts get-caller-identity`) mit dem Hinweis, was zu tun ist.
Das Erkennen ist einfach: roter Lauf, Fehlermeldung `ExpiredToken`, `/version` meldet
die alte Version. **Nachdeployen:** Secrets erneuern, dann *Actions → Deploy → Run workflow*
mit dem Tag. Weil die Pipeline gegen den *vorherigen Tag* vergleicht, würde das nächste
Release die verpasste Änderung nicht nachholen. Der manuelle Lauf ist deshalb Pflicht.

**Wer sieht oder benutzt die Secrets?** Lesen kann sie niemand, auch Admins nicht, nur
überschreiben. Benutzen können sie Workflows in diesem Repository, also alle mit
Schreibrecht (sie können einen Workflow ändern und pushen). **Logs:** Secrets werden
maskiert. Abgeleitete Werte (Base64, Teilstrings) aber nicht, darum gibt kein Skript ein
Secret aus (geprüft: kein Key und kein Token im Log der Läufe). **Forks und Pull Requests:**
Workflows aus Forks erhalten keine Secrets. `pull_request_target` mit Code aus dem Fork
wird hier nicht benutzt. Der Deploy läuft nur auf Tags und manuell, nie auf PRs.

**Schaden bei einem Leck:** Mit den Lab-Credentials kann ein Angreifer bis Session-Ende
alles tun, was `voclabs` darf: Instanzen starten (Budget des Labs verbrauchen, Mining),
Buckets lesen oder löschen, unsere App ersetzen. **Reaktion:** Session im Learner Lab
beenden bzw. zurücksetzen (macht die Credentials ungültig), neue Secrets setzen, Logs
(CloudTrail, Workflow-Läufe) auf fremde Aktivität prüfen, unbekannte Ressourcen löschen,
ggf. mit `tofu apply` den Sollzustand wiederherstellen. Die kurze Gültigkeit begrenzt den
Schaden.

**In einem echten Unternehmen: OIDC.** GitHub Actions stellt pro Lauf ein signiertes
OIDC-Token aus (`permissions: id-token: write`). In AWS vertraut ein *IAM OIDC Identity
Provider* `token.actions.githubusercontent.com`, und eine Rolle erlaubt `AssumeRoleWithWebIdentity`
nur für dieses Repository und z. B. nur für Tags `v*` oder die Environment `prod`
(Condition auf `sub`). `aws-actions/configure-aws-credentials` tauscht das Token gegen
Credentials, die eine Stunde gelten. **Es gibt dann keine gespeicherten AWS-Secrets
mehr**, nichts läuft ab und nichts kann lecken. Rechte nach Least Privilege: nur
`s3:PutObject` auf den Artifact-Bucket, `ssm:SendCommand` auf die Instanz, `s3 sync`
auf den Frontend-Bucket. Im Learner Lab ist das nicht möglich, weil man keinen
Identity Provider und keine Rolle anlegen darf.

### Ergänzung Auftrag 324-2: GitHub Environments staging und prod

Seit es zwei Umgebungen gibt, liegen die Ziele nicht mehr in Repository-Variablen, sondern
in den **GitHub Environments** `staging` und `prod`. Ein Job bekommt sie nur, wenn er
`environment:` angibt. Der Deploy-Job ist für beide gleich, nur der Wert von
`environment:` unterscheidet sich.

| Wert | wo | warum |
|---|---|---|
| `INSTANCE_ID`, `ARTIFACT_BUCKET`, `FRONTEND_BUCKET`, `WEB_CONSOLE_URL`, `FRONTEND_URL` | **Environment Variables**, in `staging` und `prod` mit **denselben Namen** | pro Umgebung verschieden, nicht geheim (ohne AWS-Credentials nutzlos). Im Log lesbar, das hilft beim Debuggen |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | **Repository-Secrets** | Beide Umgebungen liegen im selben Learner-Lab-Konto, die Credentials sind gleich. Pro Environment kopiert, müssten sie bei jeder Session zweimal erneuert werden |
| Environment Secrets | **keine** | Es gibt keinen SSH-Schlüssel und kein Passwort pro Umgebung: Das Deployment läuft über SSM mit den AWS-Credentials, die Instanz holt das Jar mit dem Instance Profile. Mit SSH gehörte hierhin ein **eigener Schlüssel pro Umgebung** (`SSH_PRIVATE_KEY`), damit ein Job mit `environment: staging` nie auf prod kommt |
| Repository-Variablen für Ziele | **keine mehr** (gelöscht) | Ein Job ohne `environment:` würde sonst still die alten Werte nehmen. So bricht er mit einer klaren Meldung ab (Schritt *Check environment variables* in `deploy.yml`) |

**Gehört gar nicht in GitHub:** der OpenTofu-State (S3, enthält alle Ressourcen-IDs),
`~/.aws/credentials` des Entwicklers, die lokale Sicherung des States vor dem Umbau
(`*.tfstate*` ist in `.gitignore`), Learner-Lab-Zugangsdaten (Login der Schule).

**Werte setzen:** nach jedem `tofu apply` `infra/update-github-env.sh <staging|prod>`. Das
Skript prüft, dass der State zur genannten Umgebung gehört, legt das Environment an
(`gh api --method PUT …/environments/<env>`) und setzt die fünf Variablen aus
`tofu output -raw`. Kontrolle: `gh variable list --env staging`.

**Nach `tofu destroy` + `tofu apply` anzupassen:** alle fünf Variablen der neu
aufgebauten Umgebung. Instanz-ID, Elastic IP (also `WEB_CONSOLE_URL`) und der
Zufallssuffix der Buckets (`ARTIFACT_BUCKET`, `FRONTEND_BUCKET`, `FRONTEND_URL`) sind neu.
Die Secrets bleiben, solange die Session gilt. **Keinen vergessen:** Das Skript setzt immer
alle Werte aus den Outputs, nie einzelne von Hand. Der Deploy-Job prüft vor dem Deployment,
dass die Variablen gesetzt sind, und `deploy/*.sh` prüfen danach von aussen, dass genau die
deployte Version unter der URL läuft. Ein vergessener, veralteter Wert macht den Lauf rot.

### Änderungen erkennen (Teil 2)

Job `changes` in [`release.yml`](../.github/workflows/release.yml):

```bash
previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$GITHUB_REF_NAME^")
git diff --name-only "$previous" "$GITHUB_REF_NAME"
```

| Pfad | gehört zu | Begründung |
|---|---|---|
| `src/main/**`, `build.gradle`, `settings.gradle`, `gradle.properties`, `gradle/**` | **Backend** | alles, was das Jar verändern kann (Code, Abhängigkeiten, Manifest, Gradle-Version) |
| `frontend/**` ausser `frontend/config.js` | **Frontend** | Inhalt des Archivs; `config.js` ist nur lokal und kommt nicht ins Archiv |
| `src/test/**` | keins | ändert das Jar nicht |
| `infra/**` | keins | Infrastruktur → `tofu plan`/`apply` von Hand |
| `deploy/**`, `.github/**` | keins | ändert *wie* deployt wird, nicht *was*; wirkt beim nächsten Deployment automatisch |
| `docs/**`, `README.md`, `webconsole/**` | keins | Doku, lokales Setup |

**Warum gegen den vorherigen Release-Tag und nicht gegen den letzten Commit?** Ein Release
umfasst alle Commits seit dem letzten Release. Zwischen `v1.2.0` und `v1.3.0` lagen hier
drei Commits (Deploy-Fixes, Workflow, Farbe). Würde man nur den letzten anschauen, gingen
Änderungen aus den früheren verloren, denn Pushes auf `main` deployen ja nicht. Der
vorherige Tag ist genau der Stand, der in der Umgebung läuft. `^` ist nötig, sonst würde
`describe` den aktuellen Tag selbst finden.

**Erster Release:** Gibt es keinen vorherigen Tag, wird alles deployt.

**Warum hilft der `paths`-Filter nicht?** `on: push: paths:` wird bei Tag-Pushes ignoriert
(er wirkt nur auf Branch-Pushes). Und er vergleicht mit dem vorherigen Stand *des Pushes*,
nicht mit dem vorherigen Release. Zudem würde er ganze Workflows ein- oder ausschalten,
statt pro Teil zu entscheiden.

### Backend deployen (Teil 3)

`deploy/backend.sh` → SSM → [`tictactest-deploy`](../infra/modules/tictactest/cloud-init.yaml.tftpl) auf der Instanz:

1. Jar aus dem privaten Bucket holen (Instance Profile)
2. **Smoke-Test:** `java -jar` mit leerem stdin als `tictactest`. Die Ausgabe muss die Frage
   nach dem ersten Zug `(0-8)` enthalten, sonst Abbruch, **die laufende Version bleibt**.
3. ablegen, `version.txt` schreiben, Symlink `current` atomar umsetzen,
   `state/backend-version` in S3 schreiben
4. `systemctl restart tictactest`

Danach prüft die Pipeline von aussen `GET /version` == Version, 24 × 5 s. Sonst ist der
Workflow rot. `concurrency: group: deploy, cancel-in-progress: false`: Ein zweites
Deployment wartet, statt parallel zu laufen oder das erste abzubrechen.

**Spieler während des Neustarts:** `systemctl restart` beendet ttyd und damit alle
laufenden Partien (alle Kindprozesse). Im Browser erscheint *Press ⏎ to Reconnect*, danach
läuft eine neue Partie mit der neuen Version. Verhindern könnte man das ohne Neustart: ttyd
startet für *jede neue* Verbindung `current/tictactoe.jar`, ein Umsetzen des Symlinks
reicht also. Laufende Partien behalten ihr altes Jar (geöffnete Datei), neue bekommen das
neue. Weitere Varianten: zweiter Dienst auf anderem Port und nginx schaltet um
(Blue/Green), oder warten, bis keine Verbindung mehr offen ist (Drain).

**Woher weiss die Instanz nach einem Neustart, welche Version sie starten soll?** Vom
Symlink `/opt/tictactest/current` auf der EBS-Disk. Eine ersetzte Instanz holt die
Version aus `s3://…/state/backend-version`.

### Frontend deployen (Teil 4)

`deploy/frontend.sh`: Zip aus dem Release entpacken → `aws s3 sync --delete --exclude config.js`.
`--delete` entfernt Dateien, die der neue Release nicht mehr hat. `--exclude config.js`
nimmt die Datei von Upload **und** Löschen aus. Danach prüft das Skript, dass
`version.json` die neue Version meldet und `config.js` noch ausgeliefert wird.

**Was, wenn das Deployment `config.js` löscht?** `app.js` bricht ab
(`window.TICTACTEST_CONFIG` ist `undefined`): kein Terminal, keine Backend-Version, die
Seite ist kaputt, und zwar bis zum nächsten `tofu apply`. Absicherung dreifach: Das
Release-Archiv enthält kein `config.js`, `sync` schliesst sie aus, und die Prüfung nach
dem Deployment schlägt fehl, wenn sie fehlt. `tofu plan` würde das fehlende Objekt
ebenfalls zeigen.

### Gezielt eine Version deployen (Teil 5)

*Actions → Deploy → Run workflow*, Tag eingeben, Backend und Frontend sind standardmässig
angehakt. Oder: `gh workflow run deploy.yml -f tag=v1.3.0`.

| Test | Ergebnis |
|---|---|
| **Rollback:** `v1.6.0` lief → `v1.3.0` deployt | [Lauf](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41817061477) grün, danach Backend `1.3.0`, Frontend zeigt `1.3.0` (grüner Header, Text ohne `GreedyPlayer`). Zurück auf `v1.6.0`: [Lauf](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41817196487). |
| **Kaputtes Jar** (Textdatei als Jar, `deploy/backend.sh 9.9.9`) | Smoke-Test: `Invalid or corrupt jarfile`, SSM-Befehl `Failed`, Skript Exit 1 nach **5 s**. `/version` meldet weiter `1.3.0`, der Dienst lief durchgehend. Bis wieder eine funktionierende Version läuft: **0 s**, sie wurde nie abgelöst. |
| **Unvollständiger Release** `v1.4.0` (echt passiert) | Während einer GitHub-Störung wurde der Release ohne Jar veröffentlicht. Deploy [rot](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41815443961): `dist/tictactoe-1.4.0.jar does not exist`, nichts verändert, `1.2.0` lief weiter. Seither wiederholt `release.yml` das Anlegen und räumt halbe Drafts weg. |
| **Nach `destroy` + `apply`** | `deploy/github-vars.sh`, dann *Run workflow* mit dem aktuellen Tag. Anzupassen sind die GitHub **Variables** `INSTANCE_ID`, `ARTIFACT_BUCKET`, `FRONTEND_BUCKET`, `WEB_CONSOLE_URL`, `FRONTEND_URL` (das Skript macht es). Secrets bleiben, solange die Session läuft. |

### Nachweis der Trennung (Teil 6)

| Fall | Release | Erkannt | Danach läuft | Lauf |
|---|---|---|---|---|
| 0 | `v1.1.0`, `v1.2.0` | vor der Automatisierung, von Hand deployt | 1.2.0 / 1.2.0 | – |
| **1. nur Frontend** (Farbe des Headers) | `v1.3.0` | Backend `false`, Frontend `true` | Backend **1.2.0** / Frontend **1.3.0** | [41815161441](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41815161441) |
| **2. nur Backend** (Titel im Jar-Manifest) | `v1.5.0` | Backend `true`, Frontend `false` | Backend **1.5.0** / Frontend **1.3.0** | [41816560459](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41816560459) |
| **3. beides** (Manifest + Spielregeln) | `v1.6.0` | beide `true` | **1.6.0** / **1.6.0** | [41816819870](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41816819870) |
| **4. Push auf `main` ohne Tag** | – | – | unverändert | z. B. CI [41816794944](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41816794944): nur Build/Test; der Workflow *Deploy* hat ausschliesslich Läufe mit Auslöser `workflow_dispatch` |

Die Backend-Änderungen sind Einträge im Jar-Manifest (`Implementation-Title`,
`-Version`, `-Vendor`) statt eines anderen Players, damit der bewertete Code aus M450
unverändert bleibt. Gespielt wird gegen den `GreedyPlayer`.

`v1.1.0`: Der automatische Deploy lief, bevor die GitHub Variables gesetzt waren, und brach
ab ([Lauf](https://github.com/TheGloo/450-tictactest-mvk/actions/runs/41813796971)).
Seither überspringt `release.yml` das Deployment, solange `INSTANCE_ID` fehlt.

---

## Teil C – Reflexion und Ausblick (Teil 7)

### Weg einer Änderung

```mermaid
flowchart LR
    subgraph Backend-Änderung
        b1[Commit src/main] --> b2[Push main:<br/>CI baut + testet,<br/>kein Deploy] --> b3[Tag v1.7.0] --> b4[release.yml:<br/>Jar + Zip bauen,<br/>Release] --> b5[changes:<br/>backend=true] --> b6[deploy.yml:<br/>Jar → S3 → SSM →<br/>Smoke-Test → Restart] --> b7[GET /version<br/>= 1.7.0]
    end
```

```mermaid
flowchart LR
    subgraph Frontend-Änderung
        f1[Commit frontend/] --> f2[Push main:<br/>CI, kein Deploy] --> f3[Tag v1.8.0] --> f4[release.yml:<br/>Zip mit version.json] --> f5[changes:<br/>frontend=true] --> f6[deploy.yml:<br/>s3 sync --delete<br/>--exclude config.js] --> f7[version.json<br/>= 1.8.0]
    end
```

### Automatisiert und manuell

| automatisiert | manuell |
|---|---|
| Build, Tests, Coverage, Mutation (CI) | Tag setzen (bewusste Entscheidung für einen Release) |
| Release mit Jar und Frontend-Archiv | `tofu plan` / `tofu apply` bei Infrastruktur-Änderungen |
| Änderungserkennung, Deployment, Versionsprüfung | Learner-Lab-Credentials pro Session in die Secrets |
| Wiederherstellung der Version auf einer ersetzten Instanz | `deploy/github-vars.sh` nach `apply` mit neuen Werten |
| | Rollback / Nachdeployen: *Run workflow* |

### Mehrere Umgebungen: dev, staging, prod

**OpenTofu:** dieselbe Konfiguration als **Modul**, pro Umgebung ein eigener Aufruf, z. B.
`envs/dev/main.tf`, `envs/staging/main.tf`, `envs/prod/main.tf` mit eigenem State-Key
(`tictactest/dev/terraform.tfstate`) oder OpenTofu **Workspaces**. Ressourcennamen
bekommen die Umgebung (`tictactest-${var.env}-web`), Tags `Environment`.

| gleich in allen Umgebungen | pro Umgebung verschieden |
|---|---|
| Module, cloud-init, Java-/ttyd-/nginx-Version, Security-Regeln, Deploy-Skripte | Name/Präfix, State, Instanztyp (dev t3.micro, prod grösser oder mehrere hinter Load Balancer), `max_players`, Domain/HTTPS, Buckets, `config.js`, Credentials/Rolle, GitHub Environment mit eigenen Variables |

### Promotion-Strategie

```mermaid
flowchart LR
    T[Tag v1.7.0] --> R[Release:<br/>Artefakte einmal gebaut]
    R -->|automatisch| D[dev]
    D -->|Smoke-Test grün| S[staging<br/>automatisch]
    S -->|E2E-Test grün +<br/>Freigabe Reviewer| P[prod]
```

- **Dasselbe Artefakt** wird weitergereicht, nicht pro Umgebung neu gebaut. Nur so ist das,
  was in prod läuft, genau das, was in staging getestet wurde. Ein neuer Build könnte durch
  andere Abhängigkeiten, Zeitstempel oder einen inzwischen geänderten `main` abweichen.
  Unterschiede pro Umgebung kommen nur aus der Konfiguration (`config.js`, Variables),
  wie hier schon beim Frontend.
- **Auslöser:** Tag → dev automatisch; erfolgreicher Test in dev → staging automatisch;
  prod über einen **manuellen Knopf** (ein `workflow_dispatch` „promote v1.7.0 to prod“
  oder ein Job mit `environment: prod`).
- **Prüfungen:** dev: Versionsabfrage + Smoke-Test (wie jetzt). staging: **End-to-End-Test**,
  der wie ein Browser eine Partie spielt, z. B. per WebSocket wie unser
  `ws-test`-Skript oder mit Playwright; dazu ein Lasttest mit 10 Verbindungen. prod: Smoke-Test
  nach dem Deployment, bei Fehler automatisch Rollback auf die vorherige Version.
- **Wer darf nach prod?** **GitHub Environments**: `prod` mit *Required reviewers*
  (z. B. Lehrperson oder Teamlead), *Deployment branches/tags* nur `v*`, eigene Secrets
  bzw. eigene OIDC-Rolle, die nur aus Environment `prod` angenommen werden kann.
- **Änderungserkennung bei mehreren Umgebungen:** „seit dem vorherigen Tag“ stimmt nur,
  wenn jede Umgebung jeden Release bekommt. Hinkt staging zwei Releases hinterher, würde
  ein Diff gegen den vorherigen Tag Änderungen auslassen. Richtig ist der Vergleich mit
  der **Version, die in der Zielumgebung läuft**: Jede Umgebung meldet ihre Version
  (`/version`, `version.json`, oder ein gespeicherter Deploy-Stand pro Umgebung), und
  das Diff läuft von *dort* zum neuen Tag. Unsere Lösung hat die Grundlage dafür schon:
  `/version` liefert den Stand des Backends, `state/backend-version` liegt in S3.

---

## Teil D – Promotion nach prod und Hotfix (Auftrag 324-3)

Gates und Freigaberegeln stehen im Testkonzept ([TESTKONZEPT.md](TESTKONZEPT.md), Kapitel 12).
Hier steht, wie die Pipeline sie umsetzt.

### Ablauf

```mermaid
flowchart LR
    T[Tag vX.Y.Z] --> R[release.yml<br/>Jar + Zip,<br/>einmal gebaut]
    R -->|automatisch| DS[deploy.yml<br/>staging]
    DS --> C3{③ Smoke-Tests +<br/>Umgebungsprüfungen}
    C3 -->|rot| X[kein prod möglich]
    C3 -->|grün: Status<br/>tictactest/staging| A{④ Abnahme<br/>acceptance.yml}
    A -->|abgelehnt| X
    A -->|angenommen: Status<br/>tictactest/abnahme| P[promote.yml]
    P --> G[Job gate:<br/>③ + ④ prüfen]
    G -->|ok| F{⑤ Freigabe<br/>Required reviewer}
    F --> DP[deploy.yml prod<br/>gleiche Artefakte]
    DP --> C6{⑥ Smoke-Tests +<br/>Umgebungsprüfungen prod}
    C6 -->|rot| RB[Rollback:<br/>Deploy prod, alter Tag]
```

| Workflow | Auslöser | macht |
|---|---|---|
| [`release.yml`](../.github/workflows/release.yml) | Tag `v*` (auch auf `hotfix/*`) | baut einmal, veröffentlicht den Release, ruft `deploy.yml` für **staging** auf |
| [`deploy.yml`](../.github/workflows/deploy.yml) | von `release.yml` / `promote.yml`, oder *Run workflow* mit Umgebung, Tag und Teilen (`auto`, `both`, `backend`, `frontend`) | Job `gate` (ohne Environment, vor der Freigabe), dann Job `deploy` mit `environment:` der Zielumgebung: Änderungserkennung, Deployment, Smoke-Tests, Umgebungsprüfungen, Report, Commit-Status |
| [`acceptance.yml`](../.github/workflows/acceptance.yml) | *Run workflow* nach der Abnahme | Ergebnis (angenommen/abgelehnt) mit Link zum Testprotokoll als Commit-Status und in den Release Notes |
| [`promote.yml`](../.github/workflows/promote.yml) | *Run workflow* mit dem abgenommenen Tag | `deploy.yml` mit `environment: prod`, `parts: auto` |

Ein Push auf `main` deployt weiterhin nichts: Keiner dieser Workflows hat einen
`push`-Auslöser für Branches.

### Schutz von prod (Teil 1)

[`infra/github-protection.sh`](../infra/github-protection.sh) setzt die Regeln als Code:

- **Required reviewers** auf `prod`: Der Job `deploy` wartet, bis die Reviewerin oder der
  Reviewer freigibt. Self-Review bleibt erlaubt (Einzelarbeit).
- **Deployment branches and tags** für `prod`: nur `main` und Tags `v*`. Hotfix-Tags heissen
  ebenfalls `vX.Y.Z` und sind damit erlaubt. Der Hotfix-**Branch** ist es nicht: Nach prod
  geht ein Hotfix nur über seinen Tag oder über *Promote* aus `main`. Ein auf einem
  Feature-Branch veränderter Workflow kommt so nie an prod.
- **Ruleset `hotfix`**: `hotfix/**` nur per PR mit grüner CI. **Ruleset `release tags`**:
  `v*` weder verschieben noch löschen.
- Alle Werte kommen aus den Environments (`vars.*`) und den Repository-Secrets, nichts ist
  fest im Workflow. `update-github-env.sh` legt ein Environment nur noch an, wenn es fehlt.
  Ein `PUT` ohne Inhalt würde sonst die Schutzregeln von prod zurücksetzen.

### Smoke-Tests und Umgebungsprüfungen (Teil 2)

Nach **jedem** Deployment, auf staging und prod, im selben Job (ein zweiter Job mit
`environment: prod` bräuchte eine zweite Freigabe). Die URLs kommen aus dem Environment. Die
Prüfungen lesen nur, der Workflow wird bei einem Fehler rot.

| [`smoke-test.sh`](../deploy/checks/smoke-test.sh) | [`environment-checks.sh`](../deploy/checks/environment-checks.sh) |
|---|---|
| Frontend erreichbar (`index.html` mit Versionsanzeige) | Instanz trägt den Tag `Environment = <umgebung>` (falsche Variablen fallen auf) |
| `config.js` zeigt auf die Web-Konsole **dieser** Umgebung | Buckets heissen `tictactest-<umgebung>-…` |
| `version.json` = erwartete Frontend-Version | Umgebung im Frontend erkennbar: staging `"staging"`, prod `null` |
| Web-Konsole erreichbar | Security Group: nur Port 80 eingehend; Port 22 von aussen zu |
| `/version` = erwartete Backend-Version | nginx verrät keine Version (`Server`-Header) |
| **Headless Chrome** rendert die Seite: angezeigt werden genau die erwarteten Versionen von Frontend und Backend | nur prod: Termination Protection aktiv, Frontend-Bucket versioniert |

„Erwartet“ ist pro Teil die neue Version, wenn der Teil deployt wurde, sonst die Version,
die vorher lief. Beide Skripte schreiben einen Markdown- und einen JUnit-Report
([`deploy/checks/lib.sh`](../deploy/checks/lib.sh)). Der Ordner wird als Artefakt
`checks-<umgebung>-<tag>-run<n>` abgelegt und erscheint in der Zusammenfassung des Laufs.
Danach schreibt der Job das Ergebnis als Commit-Status `tictactest/<umgebung>` auf den
Release-Commit, auch wenn schon das Deployment scheiterte.

Lokal geprüft (09.12.2026) gegen einen Stub-Server mit Chrome: alle 6 Smoke-Tests grün; mit
falsch erwarteter Frontend-Version 2 rot (Exit 1), Report korrekt. Die Umgebungsprüfungen
brauchen AWS und laufen erst in der Pipeline.

Die Umgebungsprüfungen sind die Prüfungen der Umgebungsmatrix aus Auftrag 324-2. Auftrag
450-2 kann weitere ergänzen: ein `check` pro Anforderung in `environment-checks.sh`.

### Promotion (Teil 3)

- **Dieselben Artefakte:** `deploy.yml` lädt Jar und Zip des Tags vom GitHub Release und
  schreibt ihre SHA-256-Prüfsummen in die Zusammenfassung. Gleiche Prüfsumme auf staging und
  prod heisst gleiche Datei. Gebaut wird nur in `release.yml`.
- **Änderungserkennung pro Umgebung:** Der Schritt *Changes against the running version*
  fragt `/version` und `version.json` **der Zielumgebung** ab und vergleicht Backend und
  Frontend getrennt per `git diff v<läuft> <tag>` (Pfadregeln wie in Teil B). Ist die
  laufende Version unbekannt, wird der Teil deployt. Das löst Szenario B: prod auf `v1.2.0`,
  `v1.3.0` abgelehnt, `v1.4.0` freigegeben → das Diff `v1.2.0..v1.4.0` enthält das
  Backend aus `v1.3.0`. Es funktioniert auch rückwärts (Rollback). Lokal mit den echten Tags
  geprüft: `v1.3.0` gegen 1.2.0 → nur Frontend, `v1.5.0` gegen 1.4.0/1.3.0 → nur Backend,
  `v1.6.0` gegen 1.6.0 → nichts, `v1.3.0` gegen 1.6.0 (Rollback) → beides. Der frühere Job
  `changes` in `release.yml` (Vergleich mit dem vorherigen Tag) ist entfernt.
- **Gates vor der Freigabe:** Job `gate` liest die Commit-Status. Fehlt einer oder ist er
  nicht `success`, ist der Lauf rot, bevor die Freigabe angefragt wird. Die Zusammenfassung
  zeigt die Gate-Tabelle, den **Link zum Testprotokoll** und den Release, dort steht das
  Protokoll zusätzlich in den Release Notes.
- **Keine parallelen Deployments in dieselbe Umgebung:** `concurrency: deploy-<umgebung>`,
  `cancel-in-progress: false`. Ein zweiter Lauf wartet. staging und prod laufen parallel.
- **Manuelles Deployment** (Rollback, Nachdeployen): *Actions → Deploy → Run workflow* mit
  Umgebung und Tag. Für prod gelten Gate und Freigabe genauso. Ein abgelehnter Release
  scheitert im Job `gate`, auch von Hand.

**Abgelaufene Learner-Lab-Credentials.** Eine Session gilt rund 4 Stunden, die Freigabe für
prod kann Tage später kommen. Umgang damit:

1. Der Job `gate` prüft die Credentials **vor** der Freigabe (`aws sts get-caller-identity`).
   Sind sie abgelaufen, wird niemand umsonst um Freigabe gebeten.
2. Der Job `deploy` prüft sie **nach** der Freigabe noch einmal und bricht mit klarer
   Meldung ab, bevor er etwas verändert.
3. Dann: Learner Lab starten, *AWS Details → AWS CLI*, die drei Repository-Secrets erneuern
   (`gh secret set AWS_SESSION_TOKEN` usw.), danach im Lauf **Re-run failed jobs**. Die
   Freigabe wird erneut verlangt, deployt wird dasselbe Artefakt vom Release. Nichts muss
   neu gebaut werden.
4. Darum: Credentials **direkt vor** der Freigabe erneuern, nicht beim Release.

Dauerhaft lösen würde das OIDC (GitHub Actions nimmt eine IAM-Rolle an, ohne gespeicherte
Schlüssel). Im Learner Lab dürfen wir keine IAM-Rollen und keinen OIDC-Provider anlegen.

### Hotfix: Vermutungen aus Auftrag 324-1 geprüft (Teil 4)

| Vermutung | Ergebnis | Anpassung |
|---|---|---|
| `release.yml` erzeugt auch für einen Tag ausserhalb von `main` einen Release | **stimmt**: Auslöser ist `push: tags: ['v*']`, ohne Bedingung auf den Branch | keine, gewollt. Der Hotfix landet automatisch auf staging |
| Änderungserkennung vergleicht mit `git describe "$TAG^"` | für `v1.6.1` → `v1.6.0`: richtig für prod, aber **falsch für staging**, wo `v1.7.0` läuft. Nur der Fix wäre deployt worden, staging hätte eine Mischung aus `v1.7.0` und `v1.6.1` gehabt | Vergleich mit der laufenden Version der Zielumgebung (siehe oben) |
| „Latest“ wird der Hotfix | **stimmt**: `gh release create` markiert ohne Angabe den neuesten Release als Latest | `--latest=false`, wenn es schon einen höheren Tag gibt. Fürs Deployment egal: Kein Workflow und keine Instanz verwendet „Latest“, eine ersetzte Instanz holt ihre Version aus `state/backend-version` im eigenen Bucket |
| Release Notes zählen Commits von `main` auf | möglich, `--generate-notes` wählt den Vorgänger selbst | `--notes-start-tag` = vorheriger Tag in der eigenen Geschichte (`v1.6.0` für `v1.6.1`) |
| `CHANGELOG.md` auf `main` kennt den Hotfix nicht | **stimmt**, der Changelog wird von Hand gepflegt | Abschnitt `[1.6.1]` kommt im Hotfix-PR und mit dem Cherry-Pick nach `main` (Anleitung, Schritt 9) |
| Hotfix-Branch ohne Regeln | **stimmt**, die Regeln galten nur für `main` | Ruleset `hotfix` |

### Notfall-Anleitung: Hotfix nach prod

Beispiel: prod läuft `v1.6.0`, staging hat `v1.7.0` in Abnahme, `main` hat weitere Commits.

1. **Rollback oder Hotfix?** Gab es vorher eine abgenommene Version ohne den Fehler und
   ändert sie keine Daten (Szenario D)? Dann **Rollback**: *Actions → Deploy → Run workflow*,
   `prod`, alter Tag, freigeben. Fertig, der Fix kommt normal über `main`. Sonst weiter.
2. **Was läuft auf prod?**
   ```bash
   curl "$(gh variable get WEB_CONSOLE_URL --env prod)version"                 # Backend
   curl "$(gh variable get FRONTEND_URL --env prod)version.json"               # Frontend
   ```
   Der Hotfix geht vom **höheren** der beiden Tags aus (hier `v1.6.0`).
3. **Hotfix-Branch vom Tag** (einmal pro Minor-Version, existiert er schon, weiterverwenden):
   ```bash
   git fetch --tags
   git switch -c hotfix/v1.6.x v1.6.0
   git push -u origin hotfix/v1.6.x
   ```
4. **Regressionstest zuerst:** Branch `fix/<kurz>` von `hotfix/v1.6.x`, Test schreiben, der
   den Fehler zeigt, committen und pushen. Die CI muss **rot** sein, das belegt den Test.
5. **Fix** committen, dazu in `CHANGELOG.md` ein Abschnitt `## [1.6.1] – <datum>` mit
   *Behoben*. CI grün. PR **auf `hotfix/v1.6.x`** (nicht auf `main`!), mergen.
6. **Tag auf dem Hotfix-Branch:**
   ```bash
   git switch hotfix/v1.6.x && git pull
   git tag v1.6.1 && git push origin v1.6.1
   ```
   `release.yml` baut, veröffentlicht `v1.6.1` (nicht „Latest“) und deployt nach **staging**.
   Die Abnahme von `v1.7.0` ist damit unterbrochen. Smoke-Tests und Umgebungsprüfungen müssen
   grün sein.
7. **Abnahme des Fixes** auf staging nach Testprotokoll, dann *Actions → Acceptance on
   staging → Run workflow*: `v1.6.1`, `angenommen`, Link zum Protokoll.
8. **Promotion:** AWS-Secrets erneuern, falls nötig, dann *Actions → Promote to prod → Run
   workflow* mit `v1.6.1`, Gate-Übersicht und Protokoll ansehen, **freigeben**. Danach
   müssen Smoke-Tests und Umgebungsprüfungen gegen prod grün sein: prod meldet `1.6.1`, sonst
   nichts Neues aus `main` oder `v1.7.0`.
9. **Fix zurück nach `main`:**
   ```bash
   git switch -c fix/backport-v1.6.1 origin/main
   git cherry-pick -x <test-commit> <fix-commit>     # -x: Herkunft steht im Commit
   ```
   CHANGELOG: Abschnitt `[1.6.1]` übernehmen. PR auf `main`, mergen.
10. **staging zurück auf den neuen Stand:** Der nächste Release von `main` enthält den Fix
    (`v1.7.1`, oder `v1.8.0`) und geht automatisch nach staging, die Abnahme beginnt dort neu.
    `v1.7.0` **ohne** Fix wird nicht mehr nach prod befördert: als *abgelehnt* festhalten
    (`acceptance.yml`, Begründung im Protokoll), sonst wäre es ein Rückschritt gegenüber `v1.6.1`.
    Liegen auf `main` schon unfertige Commits, gilt der Weg über `hotfix/v1.7.x` aus
    [environments.md](environments.md#szenario-c--hotfix).
11. **Kontrolle:** `git log origin/main --grep "cherry picked from"` zeigt den Fix auf `main`,
    der Regressionstest läuft in der CI von `main`.

### Bestehende Releases

Releases von vor diesem Auftrag haben keine Commit-Status, das Gate lässt sie also nicht
nach prod. `v1.6.0` lief geprüft auf staging und prod (Versionsprüfung, Auftrag 324-2). Damit
er als Ziel eines Rollbacks gilt, trägt die verantwortliche Person (nicht die Pipeline) die
beiden Status einmalig mit dem Vermerk „nachgetragen“ nach. `v1.4.0` (unvollständiger
Release) wird als abgelehnt markiert:

```bash
sha16=$(gh api repos/{owner}/{repo}/commits/v1.6.0 -q .sha)
sha14=$(gh api repos/{owner}/{repo}/commits/v1.4.0 -q .sha)
gh api repos/{owner}/{repo}/statuses/$sha16 -f context=tictactest/staging -f state=success -f description="nachgetragen: v1.6.0 vor 324-3 auf staging deployt und geprueft"
gh api repos/{owner}/{repo}/statuses/$sha16 -f context=tictactest/abnahme -f state=success -f description="nachgetragen: v1.6.0 lief vor 324-3 auf staging und prod"
gh api repos/{owner}/{repo}/statuses/$sha14 -f context=tictactest/abnahme -f state=failure -f description="nachgetragen: v1.4.0 unvollstaendiger Release (kein Jar)"
```

### Nachweis (Teil 5)

> *Offen: Die Fälle werden mit gültigen Learner-Lab-Credentials durchgespielt und hier mit
> Links zu den Läufen eingetragen. Abnahmen und Testprotokolle zu den Fällen 1 und 2:
> Auftrag 450-2.*

| Fall | vorher staging / prod | Ablauf | nachher staging / prod | Läufe |
|---|---|---|---|---|
| 1. Normale Promotion | | | | |
| 2. Abgelehnter Release und Überspringen | | | | |
| 3. Fehlgeschlagenes Gate | | | | |
| 4. Hotfix | | | | |
| 5. Rollback auf prod | | | | |
