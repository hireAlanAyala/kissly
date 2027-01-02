# The database

Kissly works with traditional databases: the ones whose job is to save data. Each one gets an adapter.

| Database | Works with Kissly |
|:---|:---|
| SQLite | ✓ The default: one file, nothing to install |
| Postgres | Planned |
| MySQL | Not yet |
| Convex | Too wide: it runs your rules too |
| SpacetimeDB | Too wide: it runs your rules too |

**The database saves your data. Kissly does the rest.** Your rules, live pages, workers and crons are all in your project, not in the database.

## The rules

- **One database per project.** Every action reads and saves in the same place, so a save is whole or it didn't happen.
- **Only Kissly writes to it.** No other app, service or script. What an action read is then still true when it saves.
- **Anyone may read it.** Reports, dashboards and backups are fine.

Does another service need to change something? Let it call an action. Your rules then hold for it too.

[Which databases fit, and why](https://github.com/hireAlanAyala/kissly/blob/main/docs/internal/which-databases-fit.md)
