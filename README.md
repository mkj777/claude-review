# claude-review

Review, Fixer und Auto-Merge für Pull Requests, an einer Stelle für alle meine Repos. Modell, Effort, Prompt und Ablauf stehen nur hier. Was hier auf `main` liegt, gilt sofort in jedem Repo, das den Ablauf eingeschaltet hat. In allen anderen Repos passiert nichts.

## Was passiert

1. Du drückst „Ready for review“, und Opus 5.6 prüft den PR genau einmal, vorher nicht. Einen kleinen PR liest ein Claude allein. Einen größeren teilt es auf bis zu drei Agenten auf, die gleichzeitig lesen und Funde am Code nachprüfen. Wie viele es sein dürfen, [stellst du ein](#wie-groß-ein-review-wird). Das Review kommentiert nur.
2. Gibt es Funde, geht Sonnet 5.6 sie genau einmal an. Die Änderungen werden getestet, bevor sie im PR landen. Schlagen die Tests fehl, gibt es einen zweiten Versuch, danach bleibt der PR, wie er war.
3. Ein Kommentar sagt, was geändert wurde und was offen ist.
4. Erst jetzt lässt GitHub den PR mergen, auch von Hand, siehe [unten](#mergen-erst-wenn-alles-fertig-ist).
5. Trägt der PR das Label `auto-merge`, wird er danach gemerged. Ohne das Label merged ihn niemand.

Es gibt keine Obergrenze für Funde oder Arbeitsschritte. Nur wenn ein Lauf hängt, ist nach einer Stunde Schluss.

Ein weiteres Review startet nur das Label `review-again`, auch an einem Entwurf. Die einzige Ausnahme ist ein kleines nach einem Konflikt, höchstens einmal je PR, siehe [unten](#nach-einem-konflikt). Öffnet jemand einen PR gleich als fertig statt als Entwurf, startet noch nichts; das Review kommt dann mit `auto-merge` oder `review-again`. PRs aus Forks und von Bots werden weder geprüft noch gemerged.

## Wie groß ein Review wird

| Größe | Agenten | Effort | Wofür |
|---|---|---|---|
| `normal` | höchstens 3 auf Sonnet 5.6 | `medium` | Standard |
| `large` | höchstens 5 auf Opus 5.6 | `medium` | Wichtigeres |
| `deep` | höchstens 10 auf Opus 5.6 | `high` | Kritisches, das wirklich genau geprüft werden soll |

Geleitet wird jedes Review von Opus 5.6. Es liest kleine Änderungen selbst und startet Agenten nur, wenn sie sich lohnen; `deep` nutzt sie bei größeren Änderungen immer.

- **Für ein Repo:** `size: large` unter `with:` in seiner `claude-review.yml`. Ohne Angabe gilt `normal`.
- **Für einen PR:** das Label `review-normal`, `review-large` oder `review-deep`, gesetzt vor „Ready for review“. Es zählt mehr als die Größe des Repos.

Die Zahl gilt für das ganze Review und ist fest: Jeder weitere Agent wird abgelehnt, auch bei einem riesigen PR. Wie viele es waren, steht in der Zusammenfassung des Laufs unter „Actions“.

## Einmal entscheiden: `auto-merge`

Passt dir ein Entwurf, setzt du das Label `auto-merge` und drückst „Ready for review“. Die Reihenfolge ist egal, und das Label zählt auch, wenn es erst während des Reviews dazukommt. Gemerged wird, wenn

- das Review keine Funde hat oder der Fixer alle behoben hat und
- alle Checks auf dem letzten Commit grün sind, nicht nur die Pflicht-Checks.

Ist der PR hinter `main` und das Repo verlangt den neuesten Stand, wird `main` vorher hereingeholt und noch einmal auf die Checks gewartet.

Ist ein Check rot oder gibt es einen Konflikt, wartet der Merge auf eine Korrektur, siehe [unten](#wenn-ein-check-rot-ist-oder-es-einen-konflikt-gibt). Ein Konflikt allein nimmt dem PR das Label nicht.

**Nicht** gemerged wird, wenn ein Fund offen bleibt, der Fixer etwas nennt, das du dir vorher ansehen solltest, das Review ausfällt oder jemand etwas anderes als eine Korrektur dazwischen gepusht hat. Dann geht das Label ab, und ein Kommentar sagt, warum. Setzt du es danach noch einmal, gilt der PR so, wie er ist: Es wird nur noch auf grüne Checks gewartet. Fehlt ihm noch ein Review, kommt das zuerst.

Entschieden wird erst, wenn auf dem Commit eine Minute lang kein Check mehr läuft. Bricht ein neuer CI-Lauf den alten ab, wartet der Merge also auf den neuen.

Label wegnehmen hält den Merge an, solange er wartet.

### Wenn ein Check rot ist oder es einen Konflikt gibt

Dann bleibt das Label dran, und ein Kommentar „Not merged yet“ sagt, worauf der Merge wartet. Kein Job läuft in der Zeit weiter. Erst der nächste Push startet wieder etwas, und zwar die Frage, ob er genau das behebt:

1. **Feste Regeln:** Ändert er `.github/` oder Regeln für Agenten wie `CLAUDE.md`, löscht er einen Test oder überspringt er einen, wird nicht gemerged.
2. **Ein Urteil von Opus 5.6** über alles, was seitdem von Hand geändert wurde. Was nur aus `main` dazukam, zählt nicht mit. Tut der Push mehr als nötig, schwächt er einen Test oder ist es unklar, wird nicht gemerged. Hat er einen Konflikt gelöst, kommt stattdessen einmal ein [kleines Review](#nach-einem-konflikt).
3. **Alle Checks grün** auf dem neuen Commit, auch der, der vorher rot war.

Passt alles, wird gemerged. Sonst geht das Label ab, und ein Kommentar sagt, warum.

Bei roten Checks ist auch nach zwei vergeblichen Korrekturen Schluss und nach 24 Stunden ab dem ersten Scheitern. Nach dieser Zeit merged kein Push mehr von selbst; das Label geht dann beim nächsten Push ab.

Label wegnehmen beendet das Warten. Wurde ein Check ohne Push grün, etwa weil er noch einmal lief, nimm das Label ab und setz es neu: Dann gilt der PR so, wie er ist.

#### Nach einem Konflikt

- **Er zählt nicht.** Ein Konflikt ist kein Versuch und hat keine Frist, egal wie oft er kommt. War vorher ein Check rot, steht dessen Frist so lange still, und er muss danach grün sein.
- **Ändert der Push mehr als nötig,** prüft ein kleines Review nur diesen Teil: ein Opus 5.6 ohne Agenten. Danach geht es weiter wie nach dem ersten Review: Der Fixer geht Funde einmal an, und bleibt keiner offen, wird gemerged. Das gibt es höchstens einmal je PR. Beim nächsten Mal geht das Label ab.
- **Hatte der PR den Konflikt schon, als er auf „ready“ ging oder das Label bekam,** startet GitHub da noch nichts. Der Push, der ihn löst, holt das nach, wenn `auto-merge` dran ist: Fehlt das Review noch, startet es jetzt. Gab es schon eins, wird wie oben nur geprüft, was seitdem von Hand geändert wurde. Setzt du das Label während eines Konflikts neu, beginnen auch Versuche und Frist von vorn.

#### Was ein Repo dafür braucht

Das gibt es nur, wenn in der `claude-review.yml` des Repos auch `synchronize` steht:

```yaml
on:
  pull_request:
    types: [opened, ready_for_review, labeled, synchronize]
```

Ohne das geht das Label wie bei jedem anderen Grund ab.

**Für Programme:** Jeder dieser Kommentare von `github-actions[bot]` endet mit einer Zeile `<!-- claude-review-merge {…} -->`, und die neueste gilt, solange das Label dran ist. `state` ist `waiting` oder `stopped` (endgültig). Bei `waiting` sagt `for`, worauf: `checks`, `conflict` oder `push` (ein Push kam dazwischen und wird geprüft). Dazu kommen `head` (der Commit, der scheiterte), `checks` (Namen der roten Checks; bei `conflict` die, die vorher rot waren und seitdem nicht grün), `tries` (vergebliche Korrekturen roter Checks) und `until` (Unix-Zeit). Bei `conflict` gilt `until` nicht, dort sagt `left`, wie viele Sekunden für rote Checks danach noch bleiben. `open` steht nur da, wenn es weitere Checks gibt, die schon einmal rot waren und vor dem Merge grün sein müssen, ohne dass sie als Versuch zählen.

## Mergen erst, wenn alles fertig ist

Der Pflicht-Check `review / settled` sperrt den Merge, bis Review und Fixer fertig sind. Er gilt für alle, auch für Admins und für `auto-merge`.

| Der PR | Merge |
|---|---|
| ist „ready“, das Review oder der Fixer läuft | gesperrt |
| hat einen neuen Commit vom Fixer, der noch nicht fertig ist | gesperrt |
| ist durch, auch mit offenen Funden | frei, du entscheidest |
| ist durch, und du pushst noch etwas | nach etwa einer halben Minute wieder frei, ohne neues Review |
| hat ein ausgefallenes oder noch gar kein Review | gesperrt, bis `review-again` es nachholt |
| kommt von einem Bot oder aus einem Fork | frei, denn er bekommt kein Review |

Die Sperre ist ein eigenes Ruleset `claude-review` für den Standardbranch. Die anderen Pflicht-Checks und Schutzregeln des Repos bleiben, wie sie sind. Direkt auf den Standardbranch pushen geht mit der Sperre nicht mehr, nur noch über einen PR.

**Im Notfall trotzdem mergen,** etwa wenn das Claude-Limit voll ist oder GitHub Actions ausfällt:

```
node connect.mjs pass mkj777/REPO 123
```

Das hilft auch, wenn ein PR aus einem anderen Grund gesperrt bleibt, obwohl alles fertig ist. Es gibt nur den neuesten Commit dieses PRs frei. Die anderen Pflicht-Checks gelten weiter, und der nächste Push ist wieder gesperrt. Ohne Rechner geht es im Browser: im Repo unter „Settings → Rules → Rulesets“ `claude-review` auf „Disabled“ stellen, mergen und wieder auf „Active“ stellen.

Repos mit `--by-label` haben keine Sperre, denn dort bekommen die meisten PRs nie ein Review.

## In einem Repo einschalten

```
node connect.mjs on mkj777/REPO
```

Das setzt die Tokens und die Labels und öffnet einen Entwurf-PR mit einer kleinen Datei, `.github/workflows/claude-review.yml`. Nach dem Merge läuft es. Führ den Befehl dann noch einmal aus: Erst das zweite Mal schaltet die Sperre ein, vorher würde sie jeden PR festhalten.

In einem Repo, das schon angeschlossen ist, geht es genauso. Fehlt seiner Datei etwas für die Sperre, öffnet der erste Aufruf dafür einen PR. Offene PRs, deren Review schon da ist, gibt der Befehl beim Einschalten frei. `node connect.mjs on --all` macht das für alle angeschlossenen Repos.

| Option | Wofür |
|---|---|
| `--by-label` | Kein Review von selbst, nur auf das Label `review-again` oder `auto-merge` hin. Hier zuerst „ready“, dann das Label |
| `--check "pnpm test"` | Was vor dem Push des Fixers bestehen muss, wenn es kein `scripts/check.sh` gibt |
| `--tests-on windows-latest` | Wo das läuft, sonst Linux |
| `--size large` | Wie groß ein Review wird, sonst `normal` |

Ausschalten: `node connect.mjs off mkj777/REPO`. Das nimmt zuerst die Sperre weg. Schaltest du nur den Workflow in GitHub aus, bleibt sie, und kein PR lässt sich mehr mergen. Wieder an geht es mit demselben `on`-Befehl.

## Was ein Repo selbst bestimmt

- **Ob „Ready for review“ ein Review startet:** das Ereignis `ready_for_review` in seiner `claude-review.yml`. Ohne es starten nur die Labels eins.
- **Ob `auto-merge` auf eine Korrektur wartet und nach einem Konflikt weitergeht:** das Ereignis `synchronize` in derselben Datei. Die Sperre braucht es auch, dazu `opened` und `statuses: write`.
- **Was geprüft wird:** `check` in derselben Datei, ein Befehl pro Zeile. `check-docs` ersetzt ihn, wenn der Fixer nur Markdown oder `docs/` geändert hat. `BASE` ist der Commit des Zielbranches, `HEAD~1` der Stand vor dem Fixer.
- **Was dafür installiert wird:** Liegen `pnpm-lock.yaml`, `Cargo.toml` oder `src-tauri/Cargo.toml` im Repo, kommen Node 24 mit pnpm und Rust von selbst. Braucht es etwas anderes, beschreibt das Repo es in `.github/actions/setup/action.yml`; dann gilt nur das.
- **Wie groß ein Review wird:** `size` in derselben Datei.
- **Worauf das Review achtet:** `CLAUDE.md`, `REVIEW.md` und `docs/` des Repos.

## Tokens

GitHub kennt für persönliche Accounts keine Secrets, die für alle Repos gelten. Deshalb liegen die zwei Tokens einmal im Schlüsselbund des Rechners, und dieser Befehl verteilt sie an alle Repos mit eingeschaltetem Review:

```
node connect.mjs tokens
```

Er fragt nach beiden und sagt, woher sie kommen:

- `CLAUDE_CODE_OAUTH_TOKEN` aus `claude setup-token`. Damit läuft das Modell.
- `FIXER_TOKEN`, ein [Fine-grained Token](https://github.com/settings/personal-access-tokens/new?name=claude-review+fixer&expires_in=366&contents=write) mit „Contents: Read and write“ für „All repositories“. Damit pusht der Fixer und merged `auto-merge`, denn auf einen Push oder Merge mit dem eingebauten Token startet GitHub keine CI. Ohne ihn läuft nur das Review.

Beide laufen nach einem Jahr ab. Dann steht es als Kommentar im PR, und derselbe Befehl erneuert sie überall.

`FIXER_TOKEN` darf in jedes Repo schreiben. Das Modell bekommt ihn nie zu sehen: Es arbeitet auf einem eigenen Runner und gibt nur einen Patch weiter, den ein zweiter Job prüft und pusht. Der pusht nie auf den Standardbranch und nie auf geschützte Branches. Auf den Standardbranch kommt nur etwas über einen PR mit `auto-merge`. Ändert ein PR Workflows, lässt GitHub ihn mit diesem Token nicht mergen; dann sagt der Kommentar, dass du es von Hand tun musst.

## Etwas ist kaputt

Auf dem letzten PR hier „Revert“ drücken und den neuen PR mergen. Danach haben alle Repos wieder den Stand davor. Setzt der Ablauf danach `review / settled` nicht mehr, nimm auch die Sperre weg, mit `off` oder im Ruleset. Ausgefallene Reviews startet das Label `review-again` neu.

## Etwas ändern

PR hier öffnen. `bash scripts/check.sh` prüft Workflows und Skripte. Auf „ready“ prüft sich der PR mit seiner eigenen Fassung, der neue Ablauf ist also einmal gelaufen, bevor er überall gilt. Um ihn vorher in einem anderen Repo auszuprobieren, dort in einem Test-PR `@main` durch den Branch ersetzen.
