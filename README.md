# claude-review

Review, Fixer und Auto-Merge für Pull Requests, an einer Stelle für alle meine Repos. Modell, Effort, Prompt und Ablauf stehen nur hier. Was hier auf `main` liegt, gilt sofort in jedem Repo, das den Ablauf eingeschaltet hat. In allen anderen Repos passiert nichts.

## Was passiert

1. Du drückst „Ready for review“, und Opus 5.6 prüft den PR genau einmal, vorher nicht. Einen kleinen PR liest ein Claude allein. Einen größeren teilt es auf bis zu drei Agenten auf, die gleichzeitig lesen und Funde am Code nachprüfen. Wie viele es sein dürfen, [stellst du ein](#wie-groß-ein-review-wird). Das Review kommentiert nur.
2. Gibt es Funde, geht Sonnet 5.6 sie genau einmal an. Die Änderungen werden getestet, bevor sie im PR landen. Schlagen die Tests fehl, gibt es einen zweiten Versuch, danach bleibt der PR, wie er war.
3. Ein Kommentar sagt, was geändert wurde und was offen ist.
4. Trägt der PR das Label `auto-merge`, wird er danach gemerged. Ohne das Label merged ihn niemand.

Es gibt keine Obergrenze für Funde oder Arbeitsschritte. Nur wenn ein Lauf hängt, ist nach einer Stunde Schluss.

Ein weiteres Review startet nur das Label `review-again`, auch an einem Entwurf. Öffnet jemand einen PR gleich als fertig statt als Entwurf, startet noch nichts; das Review kommt dann mit `auto-merge` oder `review-again`. PRs aus Forks und von Bots werden weder geprüft noch gemerged.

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

**Nicht** gemerged wird, wenn ein Fund offen bleibt, der Fixer etwas nennt, das du dir vorher ansehen solltest, das Review ausfällt, ein Check rot ist, es einen Konflikt gibt oder jemand dazwischen gepusht hat. Dann geht das Label ab, und ein Kommentar sagt, warum. Setzt du es danach noch einmal, gilt der PR so, wie er ist: Es wird nur noch auf grüne Checks gewartet. Fehlt ihm noch ein Review, kommt das zuerst.

Entschieden wird erst, wenn auf dem Commit eine Minute lang kein Check mehr läuft. Bricht ein neuer CI-Lauf den alten ab, wartet der Merge also auf den neuen.

Label wegnehmen hält den Merge an, solange er wartet. Hat ein PR schon Konflikte, bevor er auf „ready“ geht, startet GitHub gar nichts; erst der Push, der sie löst, und das Label danach bringen ihn weiter.

## In einem Repo einschalten

```
node connect.mjs on mkj777/REPO
```

Das setzt die Tokens und die Labels und öffnet einen Entwurf-PR mit einer kleinen Datei, `.github/workflows/claude-review.yml`. Nach dem Merge läuft es.

| Option | Wofür |
|---|---|
| `--by-label` | Kein Review von selbst, nur auf das Label `review-again` oder `auto-merge` hin. Hier zuerst „ready“, dann das Label |
| `--check "pnpm test"` | Was vor dem Push des Fixers bestehen muss, wenn es kein `scripts/check.sh` gibt |
| `--tests-on windows-latest` | Wo das läuft, sonst Linux |
| `--size large` | Wie groß ein Review wird, sonst `normal` |

Ausschalten: `gh workflow disable claude-review.yml -R mkj777/REPO`. Wieder an geht es mit demselben `on`-Befehl.

## Was ein Repo selbst bestimmt

- **Ob „Ready for review“ ein Review startet:** das Ereignis `ready_for_review` in seiner `claude-review.yml`. Ohne es starten nur die Labels eins.
- **Was geprüft wird:** `check` in derselben Datei, ein Befehl pro Zeile. `check-docs` ersetzt ihn, wenn der Fixer nur Markdown oder `docs/` geändert hat. `BASE` ist der Commit des Zielbranches, `HEAD~1` der Stand vor dem Fixer.
- **Ob der Fixer schneller prüft:** `fixer-check` und `fixer-tests-on`, siehe [unten](#schneller-prüfen-vor-dem-push).
- **Was dafür installiert wird:** Liegen `pnpm-lock.yaml`, `Cargo.toml` oder `src-tauri/Cargo.toml` im Repo, kommen Node 24 mit pnpm und Rust von selbst. Braucht es etwas anderes, beschreibt das Repo es in `.github/actions/setup/action.yml`; dann gilt nur das.
- **Wie groß ein Review wird:** `size` in derselben Datei.
- **Worauf das Review achtet:** `CLAUDE.md`, `REVIEW.md` und `docs/` des Repos.

### Schneller prüfen vor dem Push

Startet nach dem Push des Fixers ohnehin die ganze CI, reicht davor ein schneller Check, etwa Format, Lint und Typen:

```yaml
    with:
      check: bash scripts/check.sh
      tests-on: windows-latest
      fixer-check: |
        pnpm lint
        pnpm typecheck
      fixer-tests-on: ubuntu-latest
```

- `fixer-check` ersetzt `check`, `fixer-tests-on` ersetzt `tests-on`. Beide sind einzeln möglich; was fehlt, bleibt bei `check` und `tests-on`.
- `check-docs` gilt weiter, läuft aber auch auf `fixer-tests-on`.
- Was der schnelle Check nicht abdeckt, findet erst die CI nach dem Push. Dafür bekommt der Fixer keinen zweiten Versuch. `auto-merge` merged bei einem roten Check nicht, aber nur, wenn die CI des Repos diese Tests an PRs auch laufen lässt.

## Tokens

GitHub kennt für persönliche Accounts keine Secrets, die für alle Repos gelten. Deshalb liegen die zwei Tokens einmal im Schlüsselbund des Rechners, und dieser Befehl verteilt sie an alle Repos mit eingeschaltetem Review:

```
node connect.mjs tokens
```

Er fragt nach beiden und sagt, woher sie kommen:

- `CLAUDE_CODE_OAUTH_TOKEN` aus `claude setup-token`. Damit läuft das Modell.
- `FIXER_TOKEN`, ein [Fine-grained Token](https://github.com/settings/personal-access-tokens/new?name=claude-review+fixer&expires_in=366&contents=write) mit „Contents: Read and write“ für „All repositories“. Damit pusht der Fixer und merged `auto-merge`, denn auf einen Push oder Merge mit dem eingebauten Token startet GitHub keine CI. Ohne ihn läuft nur das Review.

Beide laufen nach einem Jahr ab. Dann steht es als Kommentar im PR, und derselbe Befehl erneuert sie überall.

`FIXER_TOKEN` darf in jedes Repo schreiben. Das Modell bekommt ihn nie zu sehen: Es arbeitet auf einem eigenen Runner und gibt nur einen Patch weiter, den ein zweiter Job prüft und pusht. Der pusht nie auf den Standardbranch und nie auf geschützte Branches. Auf den Standardbranch kommt nur etwas über einen PR mit `auto-merge`.

## Etwas ist kaputt

Auf dem letzten PR hier „Revert“ drücken und den neuen PR mergen. Danach haben alle Repos wieder den Stand davor. Ausgefallene Reviews startet das Label `review-again` neu.

## Etwas ändern

PR hier öffnen. `bash scripts/check.sh` prüft Workflows und Skripte. Auf „ready“ prüft sich der PR mit seiner eigenen Fassung, der neue Ablauf ist also einmal gelaufen, bevor er überall gilt. Um ihn vorher in einem anderen Repo auszuprobieren, dort in einem Test-PR `@main` durch den Branch ersetzen.
