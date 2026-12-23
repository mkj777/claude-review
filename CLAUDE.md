# claude-review

- `main` ist sofort in allen angeschlossenen Repos aktiv. Was sich hier ändert, läuft vor dem Merge einmal in einem echten PR.
- Eingaben und Secrets von `review.yml` sind die Schnittstelle zu den Repos: Neues bekommt einen Vorgabewert, Bestehendes wird nicht umbenannt.
- Das Modell des Fixers läuft nie auf einem Runner mit `FIXER_TOKEN`. Der Job `test` führt fremden Code aus und bekommt kein Secret.
- Das Repo ist öffentlich: nichts über private Repos in Code, Issues und PRs.
