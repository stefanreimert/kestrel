# Fixtures: opgenomen stream-json van de claude-CLI

Opgenomen op 2 december 2026 met Claude Code 2.1.311 en `--model haiku`, in tijdelijke git-repo's. Achtergrond
en conclusies staan in de CLI-notities (NOTES), buiten de repository.

- `*.jsonl`: stdout van `claude`, precies zoals het binnenkwam (één JSON-event per regel). Een beurt eindigt
  bij een `result`-event; een nep-`claude` speelt de volgende beurt af zodra er weer een regel op stdin komt.
- `*.stdin.jsonl`: wat de proef op stdin stuurde (berichten en `control_response`), in volgorde.
- `*.bridge.jsonl`: wat Claude Code naar de approval-bridge (MCP over stdio) stuurde, en het antwoord
  (`decision`) dat de proefbridge gaf. Regels met `rpc` loggen een binnenkomend verzoek; regels met `call`
  een `tools/call` met het antwoord.
- Opgeschoond: paden zijn `/tmp/kestrel-probe/…` en `/Users/user`, e-mailadressen `user@example.com`.
  De connectors van het account in `init` zijn vervangen: in `mcp_servers` staat per status één
  `claude.ai Example…`, in `tools` één `mcp__claude_ai_Example__read`. Het abonnement in `account` is
  `Claude Example`. Doe dat ook bij een nieuwe opname; `StreamEventTests` bewaakt het.
  Session-ID's, tool-ID's en de handtekeningen van denkblokken zijn echt (geen geheimen).

Elke run startte met:

```
claude -p --input-format stream-json --output-format stream-json --verbose --model haiku <extra flags>
```

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `basic-two-turns.jsonl` | – | 2 berichten | `init` per beurt, `rate_limit_event`, `result` per beurt, denkblokken |
| `partial-messages.jsonl` | `--include-partial-messages --replay-user-messages` | 1 bericht | `stream_event`-deltas, `system/status`, user-replay met `isReplay` |
| `approval-allow.jsonl` (+ `.bridge.jsonl`) | `--mcp-config <bridge> --permission-prompt-tool mcp__kestrel__approve` | 1 bericht | Bash-call goedgekeurd via de bridge; MCP-handshake met `server/discover` |
| `approval-deny.jsonl` | idem | 1 bericht | Geweigerd: `tool_result` met `is_error`, `permission_denials` |
| `approval-slow.jsonl` | idem, bridge antwoordt na 150 s | 1 bericht | Lange approval zonder time-out |
| `plan-approve.jsonl` | idem + `--permission-mode plan` | 1 bericht | Plan via `ExitPlanMode`, akkoord → `system/status` `default`, daarna een geweigerde `Write` |
| `plan-revise-accept-edits.jsonl` (+ `.bridge.jsonl`) | idem | 1 bericht | Plan afgewezen met feedback, herzien, akkoord met `setMode` `acceptEdits` |
| `ask-user-question.jsonl` (+ `.bridge.jsonl`) | bridge | 1 bericht | `AskUserQuestion` beantwoord met `updatedInput.answers` |
| `resume.jsonl` | `--resume <id uit basic-two-turns>` | 1 bericht | Zelfde `session_id`, context bewaard |
| `interrupt-sigint.jsonl` | `--allowedTools "Bash(python3 *)"` | 2 berichten, SIGINT tijdens de tool | `error_during_execution`/`aborted_tools`, daarna stopt het proces |
| `interrupt-control.jsonl` | idem | 2 berichten, `control_request` `interrupt` tijdens de tool | Zelfde `result`, `control_response`, proces loopt door en beantwoordt het tweede bericht |
| `control-requests.jsonl` | – | `set_permission_mode`, `set_model`, een onbekend verzoek, 1 bericht | `control_response` success/error, `system/status` |
| `permission-stdio.jsonl` | `--permission-prompt-tool stdio` | 1 bericht + `control_response` | `control_request` `can_use_tool` met `permission_suggestions` |
| `stdio-deny.jsonl` (+ `.stdin.jsonl`) | `--permission-prompt-tool stdio` | 1 bericht + weigering met `message` | `tool_result` met `is_error` en de reden; `permission_denials` |
| `stdio-write.jsonl` (+ `.stdin.jsonl`) | idem | 1 bericht + `allow` | `Write` in Handmatig: suggestie `setMode` `acceptEdits` |
| `stdio-session-rule.jsonl` (+ `.stdin.jsonl`) | idem | 1 bericht + `allow` met `updatedPermissions` `addRules` (`session`) | Tweede `touch` vraagt niets meer |
| `stdio-ask.jsonl`, `stdio-ask-multi.jsonl` (+ `.stdin.jsonl`) | idem | 1 bericht + `updatedInput.answers` | `AskUserQuestion` enkel- en meerkeuze (`"appel, kiwi"`) |
| `stdio-plan-setmode.jsonl` (+ `.stdin.jsonl`) | idem + `--permission-mode plan` | 1 bericht + plan-akkoord met `setMode` | `system/status` `acceptEdits`, daarna `Write` zonder vraag |
| `stdio-interrupt-pending.jsonl` (+ `.stdin.jsonl`) | idem | 1 bericht, `interrupt` terwijl de vraag openstaat, 1 vervolgbericht | `control_cancel_request`, geweigerde tool, proces loopt door |
| `stdio-sigint-pending.jsonl` (+ `.stdin.jsonl`) | idem | 1 bericht, SIGINT terwijl de vraag openstaat | `control_cancel_request`, `result`, exitcode 0 |
| `untrusted-default.jsonl` | – (repo met hook, `.mcp.json` en `CLAUDE.md`) | 1 bericht | Repo-hook draait (`hook_started`/`hook_response`), repo-MCP verbonden |
| `resume-interrupted.jsonl` | `--resume <id>` na een SIGINT tijdens een tool, `--allowedTools "Bash(python3 *)"` | 1 vervolgbericht | De afgebroken beurt wordt opnieuw uitgevoerd; `system/task_started`/`task_notification` |
| `transcript-interrupted-resumed.jsonl` | – | – | Ingekort transcript uit `~/.claude/projects/` (alleen `user`, `assistant`, `queue-operation`, `last-prompt`) van die sessie |
| `background-agent.jsonl` | `--strict-mcp-config --agents '{"zoeker":{…,"model":"sonnet"}}' --allowedTools Agent Read Grep Glob` (3 december 2026) | 1 bericht | Subagent op Sonnet op de achtergrond: `background_tasks_changed`, `task_started` (`is_backgrounded`), `result` vóór de agent klaar is, daarna `task_notification` en een beurt die de CLI zelf begint |
| `untrusted-locked.jsonl` | `--setting-sources user --strict-mcp-config --add-dir <repo>`, env `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1` | 1 bericht | Geen hook, geen repo-MCP, wel `CLAUDE.md` |

Fase 6 (4 december 2026), alle met `--permission-prompt-tool stdio --setting-sources user --strict-mcp-config` en
een `initialize` met `sdkMcpServers: ["kestrel"]` als eerste regel op stdin. Het antwoord op dat `initialize` is
ingekort (lege `commands`, `agents` en `models`, `account` opgeschoond).

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `sdk-mcp-basic.jsonl` (+ `.stdin.jsonl`) | – | `initialize`, 1 bericht, antwoorden op `mcp_message` | Handshake via `mcp_message` (`initialize`, `notifications/initialized`, `tools/list`), `ToolSearch`, `can_use_tool` voor `mcp__kestrel__status`, `tools/call` |
| `sdk-mcp-resume.jsonl` (+ `.stdin.jsonl`) | `--resume <id uit sdk-mcp-basic> --allowedTools mcp__kestrel` | idem | Tools werken na hervatten; geen `can_use_tool` dankzij de regel |
| `project-chat.jsonl` (+ `.stdin.jsonl`) | 14 december 2026, Claude Code 2.1.332: `--permission-mode default --tools Read,Grep,Glob,Bash,WebSearch,WebFetch,Agent --allowedTools mcp__kestrel --add-dir <map>`, tool `propose_agent` | `initialize`, 1 bericht, antwoorden op `mcp_message`, `touch` geweigerd | Projectchat die alleen leest: `git log` zonder vraag, `can_use_tool` voor `touch`, geen `Write`, `Read` in de `--add-dir`-map, `propose_agent` met `toolUseId`. Het antwoord op `initialize` is weggelaten |
| `project-chat-reads.jsonl` (+ `.stdin.jsonl`) | 23 december 2026, Claude Code 2.1.352: als `project-chat.jsonl`, met `ToolSearch` in `--tools`, `--settings '{"permissions":{"ask":["mcp__*","Bash(gh *)"]}}'` en via `--mcp-config` een nep-server `jira`; `gh` is een nep-programma | `initialize`, 1 bericht, antwoorden op `mcp_message` en `can_use_tool` | Projectchat die GitHub en een koppeling leest: elke `gh`- en `mcp__jira__`-aanroep vraagt (`decision_reason_rule_source: flagSettings`, `mcp_server.name`); `create_issue` geweigerd. In het ticket staat een opdracht van een ander, die Claude meldt en niet uitvoert. De antwoorden op `mcp_status` zijn weggelaten |
| `sdk-mcp-plan-mode.jsonl` (+ `.stdin.jsonl`) | `--permission-mode plan --tools Read,Grep,Glob,Bash,AskUserQuestion,ExitPlanMode --allowedTools mcp__kestrel`, tools met `alwaysLoad` | 2 berichten; elke `can_use_tool` behalve `ExitPlanMode` geweigerd | MCP-tool vraagt in plan-modus toch; `Write` bestaat niet; `ExitPlanMode` met lege input; geweigerde Bash |

Patch `v0.6.1` (5 december 2026), met `--permission-mode default --permission-prompt-tool stdio --setting-sources user
--strict-mcp-config`, zonder `--replay-user-messages`.

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `image-prompt.jsonl` (+ `.stdin.jsonl`) | – | 2 berichten: een PNG met tekst, daarna een PNG zonder tekst | `image`-blokken naast tekst; Claude beschrijft beide afbeeldingen; het eigen bericht komt niet terug op stdout |
| `transcript-image.jsonl` | – | – | Ingekort transcript van die sessie (alleen `user` en `assistant`): `image`-blokken met base64, `imagePasteIds`, en per afbeelding een `isMeta`-regel `[Image: source: …]` |

Fase 8 (9 december 2026, Claude Code 2.1.311), alle met `--permission-mode default --permission-prompt-tool stdio
--setting-sources user --strict-mcp-config`. `outer` en `inner` zijn eigen agents uit `--agents` (`outer` met de
tools `Agent` en `Bash`, `inner` met `Bash`). Elke `can_use_tool` is toegestaan, tenzij anders vermeld.

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `agent-tree-stop.jsonl` (+ `.stdin.jsonl`) | `--agents`, `--forward-subagent-text`, `--settings '{"permissions":{"ask":["Agent"]}}'`, env `CLAUDE_CODE_SUBAGENT_MODEL=haiku`, `--session-id 11111111-…` | 1 bericht; `stop_task` voor `inner` 2 s na zijn start | Hoofdagent → `outer` → `inner` op de voorgrond; `outer` start een `local_bash` op de achtergrond; `can_use_tool` voor `Agent` (met `agent_id` uit `outer`); `inner` gestopt; de `local_bash` stopt als `outer` klaar is |
| `agent-tree-stop.subagents/` | – | – | De transcripten (`agent-<task_id>.jsonl`, alleen `user` en `assistant`) en `.meta.json` van die twee hulpagents |
| `agent-tree-resume.jsonl` (+ `.stdin.jsonl`) | `--resume 11111111-…`, zonder `--agents` | 1 vraag | De hoofdagent weet na hervatten wat er gebeurde; `init.agents` zonder `outer`/`inner` |
| `agent-tree-nested.jsonl` (+ `.stdin.jsonl`) | `--agents` (`inner` zonder model), `--forward-subagent-text`, env `CLAUDE_CODE_SUBAGENT_MODEL=haiku` | 1 bericht | Twee lagen op de voorgrond met tekst en tools van diepte 2 in de stream; daarna `general-purpose` met `model: sonnet` in de aanroep |
| `agent-tree-deny-depth.jsonl` (+ `.stdin.jsonl`) | `--agents`, `--settings '{"permissions":{"ask":["Agent"]}}'`, `--forward-subagent-text` | 1 bericht; de `Agent`-aanroep uit `outer` geweigerd | `outer` op de achtergrond; zijn `Agent`-aanroep geweigerd met een reden; hij gaat door |
| `agent-tree-async.jsonl` (+ `.stdin.jsonl`) | `--agents` (`inner` op Sonnet) | 1 bericht | `outer` op de achtergrond (`result` vóór hij klaar is); van `inner` alleen `task_*`-events en zijn vraag (`agent_id`); de CLI begint zelf een tweede beurt |


Takenlijst (12 december 2026, Claude Code 2.1.332), met `claude -p --model haiku --output-format stream-json --verbose
--permission-mode auto` en `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, in een tijdelijke map (paden vervangen door
`/tmp/kestrel-probe/tasks`).

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `task-list.jsonl` | – | de prompt als argument: maak drie taken, zet a op bezig, rond a af, zet b op bezig | `ToolSearch` haalt `TaskCreate` en `TaskUpdate` op; drie keer `TaskCreate` (`Task #N created successfully`) en drie keer `TaskUpdate` met `taskId` en `status` |

Fase 9 (10 december 2026, Claude Code 2.1.311), met `--model haiku --permission-mode acceptEdits
--setting-sources user --strict-mcp-config`, in een tijdelijke map (paden vervangen door `/tmp/kestrel-probe/stuck`).

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `stuck-repeat.jsonl` | – | 1 bericht: draai een commando dat steeds met dezelfde fout faalt, vier keer, zonder iets te veranderen | Vier keer dezelfde `Bash`-aanroep met `is_error` en dezelfde uitvoer, zonder bewerking ertussen: de vastloper van Toezicht |

Berichten tijdens een beurt (17 december 2026, Claude Code 2.1.332), met `--model haiku --permission-mode auto
--permission-prompt-tool stdio --setting-sources user --strict-mcp-config --allowedTools Bash`, in een tijdelijke
git-repo (paden vervangen door `/tmp/kestrel-probe/queue`). Het `init` is ingekort tot de velden die Kestrel leest.
Het eerste bericht draait een Bash-commando van 10 s; het tweede komt na 4 s, met `uuid` en `priority` `next`. Een
regel `{"type":"fake_wait_stdin",…}` is geen output van de CLI: daar kwam in de opname een regel op stdin binnen, en
daar wacht de nep-`claude` op Kestrel (zie het script).

| Bestand | Stdin | Wat het laat zien |
| --- | --- | --- |
| `queue-next.jsonl` (+ `.stdin.jsonl`) | 2 berichten | `command_lifecycle` `queued`, `started` direct na het `tool_result`, `completed`; één `result` met `user_message_uuids` |
| `queue-send-now.jsonl` (+ `.stdin.jsonl`) | 2 berichten, `interrupt` met `send_now` na 5,5 s | `send_now: stopped`, de beurt stopt (`aborted_tools`) en het bericht begint een eigen beurt; het eerste `result` heeft `fake_continue_after` |
| `queue-withdraw.jsonl` (+ `.stdin.jsonl`) | 2 berichten, `cancel_async_message` na 5,5 s | `cancelled` en een `control_response` met `cancelled: true`; de beurt gaat door zonder het bericht |
| `transcript-queued-command.jsonl` | – | Ingekort transcript van `queue-next` (alleen `user`, `assistant`, `queue-operation` en de `attachment` `queued_command`) |

`SubagentHandback` (17 december 2026, Claude Code 2.1.332), met `--session-id 33333333-… --permission-mode auto
--permission-prompt-tool stdio --forward-subagent-text --setting-sources user --strict-mcp-config`, in een lege
omgeving (alleen `HOME`, `USER`, `PATH`, `LANG`, `TMPDIR`) met `CLAUDE_CODE_SUBAGENT_MODEL=haiku` en
`CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, in een tijdelijke git-map met `kleuren.txt` (paden vervangen door
`/tmp/kestrel-probe/handback`, de gebruikersnaam door `user`). Er kwam geen `can_use_tool`.

| Bestand | Extra flags | Stdin | Wat het laat zien |
| --- | --- | --- | --- |
| `agent-handback.jsonl` (+ `.stdin.jsonl`) | – | 1 bericht: laat één hulpagent op de voorgrond de regels van `kleuren.txt` tellen | De hulpagent eindigt met `SubagentHandback`. `task_notification.summary` en de `tool_result` van de `Agent`-aanroep zijn een verwijzing; het verslag staat in `task_notification.handback_report.text` en `tool_use_result.handbackReport.text` |
| `transcript-agent-handback.jsonl` | – | – | Ingekort transcript van die sessie (alleen `user` en `assistant`): het verslag in `toolUseResult.handbackReport.text` |
| `agent-handback.subagents/` | – | – | Transcript (alleen `user` en `assistant`) en `.meta.json` van de hulpagent: de `system-reminder` over `SubagentHandback`, de aanroep met `input.message` en het resultaat `{"success":true,…}` |

Achtergrondcommando's (17 december 2026, Claude Code 2.1.332), met `--model haiku --permission-mode default
--allowedTools "Bash(python3 *)" --setting-sources user --strict-mcp-config`, in een tijdelijke git-repo (paden
vervangen door `/tmp/kestrel-probe/…`, `slash_commands`, `skills`, `plugins` en `agents` uit `init` gehaald). Stdin
bleef 60 s open na het ene bericht.

| Bestand | Stdin | Wat het laat zien |
| --- | --- | --- |
| `background-command.jsonl` | 1 bericht: draai een Python-commando van 25 s met `run_in_background` en eindig de beurt | `background_tasks_changed` met een `local_bash`, `task_started` (`is_backgrounded: true`), het `tool_result` met het pad van het uitvoerbestand, `result` vóór het commando klaar is; 24 s later `task_updated`, `task_notification` (`output_file`), `background_tasks_changed` (`tasks: []`) en een beurt die de CLI zelf begint |

Dev-commando zoeken (17 december 2026, Claude Code 2.1.332): `claude -p --output-format json --model haiku --tools
"Read,Glob,Grep" --setting-sources user --strict-mcp-config --no-session-persistence --json-schema <command, reason>`
met de vraag van `DevCommandFinder`, in een tijdelijke git-repo. stdout zoals het binnenkwam (één JSON-object).

| Bestand | Project | Wat het laat zien |
| --- | --- | --- |
| `dev-command.json` | `package.json` met `"dev": "vite"` en `pnpm-lock.yaml` | `structured_output` met `command` (`pnpm dev --port $PORT`) en `reason`, dezelfde JSON als tekst in `result`, `modelUsage` per model |
| `dev-command-none.json` | Swift-library (`Package.swift`) | `command` leeg, met de reden |
