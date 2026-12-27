# Commands

Every command reads `lore.toml` from the working directory, or the file
`--config FILE` (or `LORE_CONFIG`) names, and the environment.

| Command | Does |
|---|---|
| `lore init` | create the database tables, the front page and (in `static` mode) the admin named by `LORE_INIT_ADMIN`, else `admin`, printing its password once |
| `lore serve [--migrate] [--publish]` | serve the wiki; `--migrate` updates the tables first, `--publish` keeps the publish targets current |
| `lore health` | ask the running server whether it is healthy (the container's health check) |
| `lore check [--settings]` | look for damage: tables not current, a revision changed outside lore, a page out of step with its history, broken links, faulty templates; `--settings` prints the configuration instead |
| `lore import source DIR` | read a folder of `.md` and `.rst` files into pages, its other files into file pages |
| `lore import docx\|odt FILE [--name PAGE]` | read a document into one page, its pictures into file pages |
| `lore import dokuwiki DIR [--prefix P]` | read a DokuWiki's `data` folder |
| `lore convert PAGE FORMAT [--lossy]` | save a page in another format (`markdown`, `myst`, `rst`) |
| `lore export source\|html OUT` | export the wiki as files or as a static site |
| `lore export pdf\|docx\|odt FILE` | export the wiki as a book |
| `lore publish [NAME]` | publish to the targets in `lore.toml` |
| `lore user add\|passwd\|remove\|list` | users (`static` mode) |
| `lore group add\|remove\|list\|members\|grant\|revoke` | groups and their permissions |
| `lore policy set\|list` | where review is required |
| `lore token add\|list\|remove` | API tokens |
| `lore purge PAGE REV --reason TEXT` | blank one old revision's text |
| `lore audit` | list every purge and anonymization |
| `lore dump --out FILE` | write the whole wiki into a new file (mode 0600) |
| `lore load FILE` | fill an empty database from a dump |

`lore COMMAND --help` lists each command's options. Every command exits 1
with one line on standard error when something is the user's to fix (a
setting, a name, the database), and `lore check` when it found damage.

The command line is trusted: whoever runs it owns the database, so it is not
asked for permissions the way the browser and the API are.
