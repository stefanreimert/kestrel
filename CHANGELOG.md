# Changelog

Alle wijzigingen per versie. Kestrel toont de sectie van een nieuwe versie bij een update.

## [Unreleased]

## [0.51.0] - Zie een nieuwere Claude Code op het andere kanaal

- **Je ziet een nieuwere Claude Code op het andere kanaal.** Bij *Instellingen › Updates* zei Kestrel *Up-to-date* als
  je eigen Homebrew-pakket niets nieuwers had, ook als het andere al verder was. Nu staat daaronder *Ander kanaal* met
  de versie en het pakket, bijvoorbeeld `claude-code@latest`. Wisselen doe je zelf met Homebrew.

## [0.50.0] - Een review gaat naar een verse hulpagent

- **Een review gaat naar een verse hulpagent.** Vraag je een hoofdagent om een review of om iets opnieuw na te kijken,
  dan start hij daarvoor telkens een nieuwe hulpagent, niet een die het werk maakte of al eerder nakeek. Die krijgt je
  oorspronkelijke vraag en de wijzigingen, en bij een hercontrole ook de eerdere bevindingen en wat de agent daartegen
  inbracht. Zelf een review starten doet de agent hierdoor niet. Dit geldt voor nieuwe agents.

## [0.49.0] - Gesprekken worden eerder samengevat

- **Gesprekken worden eerder samengevat.** Uit zichzelf vat Claude Code een gesprek met Opus, Sonnet of Haiku samen
  rond 370k tokens, en elke stap van een agent leest die hele context opnieuw. Nu gebeurt dat rond 170k. Dat scheelt
  tokens bij lange gesprekken, maar er wordt vaker samengevat en details van eerder in het gesprek kunnen verloren
  gaan.
  - Kies het bij *Instellingen › Agents › Gesprek samenvatten*: rond 170k (standaard) of *Zoals Claude Code*. Het
    geldt voor agents en de projectchat vanaf de volgende start van hun proces.
  - Een lang gesprek dat al boven die grens zit, wordt bij je volgende bericht eerst samengevat.
  - Bij rond 170k zie je de signalen *Grote context* en *Context bijna vol* vrijwel niet meer.

## [0.48.0] - Draai je project vanuit de projectchat

- **Draai je project vanuit de projectchat.** Boven het gesprek staat *Project draaien*. *Starten* haalt de nieuwste
  stand van je standaardbranch naar je eigen map, draait zo nodig het setup-script en start de dev-server op een vrije
  poort. Daarna staan er *Openen in browser* en *Stop*.
  - Je map gaat alleen vooruit als hij op de standaardbranch staat, er niets in staat dat niet gecommit is en er geen
    eigen commits op staan. Anders verandert Kestrel er niets aan: het start wat er staat en zegt waarom het niet
    bijwerkte. De projectchat leest daarna ook de nieuwe code.
  - Het setup-script en het startcommando zijn die van de repo-instellingen, dezelfde als in een worktree. In je eigen
    map draait het setup-script alleen opnieuw na een nieuwe commit, een wijziging in het script of een mislukking.
    Mislukt het, dan start er niets tot je *Toch starten* kiest. *Stop* breekt ook een installatie af die nog loopt.
  - Vraag je in de chat of je de app kunt zien, dan zet Claude er een kaart met *Starten* neer. Er begint niets voordat
    je klikt.
  - *Toon uitvoer* laat het setup-script of de terminal van de dev-server zien. *Laatste 50 regels naar Claude sturen*
    geeft een foutmelding door aan de chat.

## [0.47.0] - Open een bestand met ⌘P

- **Open een bestand met ⌘P.** Typ een deel van de naam en druk op ↩: het bestand staat in het leesvenster, ook als git
  het negeert, zoals `.env`. Zo lees je een wachtwoord of een ander gegeven na zonder dat er iets naar Claude gaat.
  - ⌘P zoekt in de worktree van de agent die je ziet, en op de pagina van een repo in de hoofdmap. Een `.env` die een
    nieuwe worktree niet meekreeg, vind je daar.
  - Genegeerde mappen met wat een programma maakte of ophaalde, zoals `node_modules`, blijven erbuiten, net als andere
    genegeerde mappen met meer dan 200 bestanden.

## [0.46.0] - Agents geven afgebakend werk aan een hulpagent op een lichter model

- **Agents geven afgebakend werk aan een hulpagent op een lichter model.** Elke agent die Kestrel start, een
  hoofdagent en een uitbestede agent, heeft nu vier vaste hulpagents: `explorer` zoekt uit en leest alleen (Haiku),
  `implementer` bouwt één stuk volgens een bestaand patroon (Sonnet), `test-writer` schrijft en draait tests (Sonnet)
  en `docs-writer` past documentatie aan (Haiku). Zijn rol zegt dat hij afgebakend werk met een duidelijke opdracht
  aan de passende hulpagent geeft, ook als je er niet om vraagt.
  - De agent houdt zelf het plan, ontwerpkeuzes, gedeelde code, berekeningen, rechten en beveiliging en de
    eindcontrole. Wat kleiner is dan de uitleg ervan, doet hij ook zelf. Hij beslist per stuk; Kestrel besteedt zelf
    niets uit. Een hulpagent doet alleen zijn deel, commit en pusht niet en sluit af met een kort verslag.
  - Een hulpagent draait nooit op een zwaarder model dan zijn agent, en een vaste hulpagent nooit op Fable of Opus.
    Een agent die op Haiku begint, heeft ze daarom niet. Vraagt een agent toch een zwaarder model voor een hulpagent,
    ook voor een van Claude Code zelf zoals `Explore`, dan zet Kestrel dat terug naar het model van de agent; dat
    staat in het logboek.
  - In *Zijn agents* staat bij een hulpagent welke het is, naast zijn model en opdracht, ook als hij klaar is. De
    projectchat ziet met de tool `agents` per agent zijn hulpagents: welke, op welk model, de opdracht in het kort en
    of ze klaar zijn.
  - Heeft je repo een eigen `.claude/agents/<naam>.md` met dezelfde naam, of heb je er zelf een in `~/.claude/agents`,
    dan gaat die voor.
  - Uitzetten kan per project: *Project-instellingen… › Afgebakend werk naar hulpagents*. Het staat aan. Een
    wijziging geldt voor agents en gesprekken die daarna beginnen.
  - In een proef gaf een agent op Opus drie formuliervelden aan drie `implementer`s en drie `test-writer`s op Sonnet
    en de README aan een `docs-writer` op Haiku, en deed hij een wijziging van een paar regels zelf. Een agent op
    Sonnet deed hetzelfde werk steeds zelf: zijn `implementer` draait op hetzelfde model.

## [0.45.1] - Schrijven in CLAUDE.md vraagt niet meer om vertrouwen

- **Een agent die in `CLAUDE.md` schrijft, vraagt niet meer om vertrouwen.** Kestrel vroeg opnieuw om vertrouwen zodra
  `CLAUDE.md` in de map van een agent veranderde. Houden je agents daar een woordenlijst of notities in bij, dan kwam
  de balk met *Vertrouwen…* bij bijna elke agent terug. Instructiebestanden (`CLAUDE.md`, `.claude/CLAUDE.md` en
  `.claude/rules/*.md`) tellen nu niet meer mee: Claude Code laadt ze ook zonder vertrouwen, dus de vraag beschermde
  niets. Kestrel vraagt nog wel opnieuw bij alles wat vertrouwen aanzet: hooks, MCP-servers, agents, skills, commando's
  en instellingen van de repo.
  - Wat je eerder goedkeurde, blijft goedgekeurd. Bij de start neemt Kestrel dat over voor de hoofdmap en elke
    worktree, dus je hoeft niets opnieuw te bevestigen.

## [0.45.0] - Kestrel herkent een pull request die een agent zelf maakt

- **Kestrel herkent een pull request die een agent zelf maakt.** Maakte of mergede een agent zijn pull request zelf
  met `gh`, dan wist Kestrel daar niets van: de agent bleef op *Review* staan, ook als zijn werk al in main zat. Nu
  kijkt Kestrel aan het eind van elke beurt, en één keer bij het starten, of de branch van de agent een pull request
  heeft, en koppelt die. Daarna gaat alles zoals na *Commit en PR…*: de agent staat op *PR open*, je ziet de CI, en na
  de merge ruimt Kestrel op.
  - Een pull request die al gemerged is, telt alleen als de agent er daarna geen commits bij heeft gemaakt. Anders is
    er werk dat nog niet in main zit en blijft de agent staan zoals hij stond.
  - Een pull request van vóór de agent (eerder werk op een branch met dezelfde naam), uit een fork of gesloten zonder
    merge laat Kestrel met rust. Een uitbestede agent krijgt er geen: zijn werk gaat naar zijn hoofdagent.

## [0.44.1] - Altijd toestaan in deze repo is terug bij een agent

- **Altijd toestaan in deze repo is terug bij een commando van een agent.** Sinds 0.41.0 had de kaart waarmee een agent
  toestemming vraagt voor een commando alleen nog *Eenmalig toestaan* en *Weigeren…*. Vraagt Claude Code toch nog om
  een commando dat je al voor de repo had toegestaan, dan gaat dat ook weer vanzelf door.

## [0.44.0] - De projectchat voert commando's uit, met een kaart per commando

- **De projectchat kan commando's uitvoeren, met een kaart per commando.** Een commando dat meer doet dan lezen, zoals
  `supabase start`, `npm install` of `npm test`, weigerde Kestrel in de projectchat. Nu legt hij het met een kaart aan
  je voor: *Eenmalig toestaan* of *Weigeren…*.
  - De chat vraagt het elke keer opnieuw: de kaart heeft geen *Altijd toestaan* en de chat heeft geen auto-modus. Ook
    *Veilige commando's vanzelf toestaan* geldt hier niet. Het commando draait in je eigen map van de repo, niet in
    een worktree; dat staat op de kaart.
  - Lezen gaat nog steeds vanzelf door. Wil de chat buiten het project lezen, dan vraagt hij dat nu ook met een kaart
    in plaats van het te weigeren.
  - Bestanden schrijven of bewerken kan de chat nog steeds niet: bouwen blijft werk voor een agent. Op GitHub
    verandert er niets: mergen, `gh api` en verwijderen blijven geweigerd.
  - Het label bovenaan de chat zegt nu *verandert niets zonder jou*.
- **De projectchat mag vragen welke versie van een programma er staat.** Een regel als `node --version` weigerde
  Kestrel, omdat hij `node` niet als alleen lezen herkende. Nu gaat zo'n vraag vanzelf door voor `node`, `npm`,
  `python3`, `ruby`, `swift`, `xcodebuild`, `git` en `docker`. Met `docker version` en `docker info` ziet de chat ook
  of Docker draait.
  - Alleen programma's waarvan gemeten is dat de versievraag niets anders doet, staan op de lijst. `pnpm` en
    `supabase` staan er daarom niet op: `pnpm --version` haalt eerst de pnpm op die de repo noemt en start die, en
    `supabase --version` werkt zijn telemetrie bij en maakt een verbinding buiten je Mac. Zo'n vraag komt als kaart
    bij je. Of een ander programma er staat, ziet de chat zonder kaart met `which`.

## [0.43.0] - Skills kiezen met een / in het berichtveld

- **Skills in het berichtveld.** Typ `/` in het berichtveld van een agent en je krijgt een lijst met skills en
  commando's, zoals in Claude Code zelf: die van de repo, die van jezelf en uit plugins, en de skills van Claude Code.
  Typen filtert, ↑↓ kiest, ⇥ of ↩ vult de naam in. Daarna staat in grijs wat je erachter kunt typen.
  - De lijst is er meteen, ook na een herstart: Kestrel onthoudt per repo wat Claude Code het laatst noemde.
  - Commando's voor de terminal, zoals `/model` en `/color`, staan er niet in. Ze werken nog wel als je ze uittypt.
  - In een repo die je niet vertrouwt, staan de skills van die repo er niet bij.

## [0.42.1] - Verwijderen en opruimen blijven niet meer hangen

- **Een agent verwijderen of opruimen blijft niet meer hangen.** Soms bleef een agent in de zijbalk staan, of kon je hem
  niet meer verwijderen, ook niet als zijn werk klaar en gemerged was.
  - Kan git de map niet in één keer weghalen (een dev-server schrijft er nog in, of er staat een map in die alleen
    leesbaar is), dan maakt Kestrel dat zelf af. Voorheen bleef er een halve map achter die git niet meer kende, en
    daarna mislukte elke poging.
  - Staat zo'n halve map er nog van eerder, dan haalt *Verwijderen…* hem alsnog weg. Staan er nog bestanden in, dan
    vraagt Kestrel het eerst nog een keer, want git kan niet meer zeggen wat het zijn.
  - De terminal-tabs van de agent, met bijvoorbeeld de dev-server, sluiten nu vóór de map weggaat in plaats van erna.
  - Kan git de branch niet verwijderen, bijvoorbeeld omdat je hem ergens anders hebt uitgecheckt, dan verdwijnt de
    agent toch. De melding zegt dat de branch blijft staan en waarom.
  - *Opruimen* toont gemerged werk nu ook na een squash-merge, archiveert de sessies van de agent en haalt de branch
    weg als die precies de gemergde commit is.
  - In een repo met submodules kon een schone worktree nooit weg; nu wel.
  - Is de map van een agent al weg of half verwijderd, dan merkt Kestrel nu toch dat zijn PR gemerged is.

## [0.42.0] - Toezicht meldt een grote context

- **Grote context.** Het signaal *Context bijna vol* kwam pas op 90% van het venster. Met een venster van 1M tokens
  gebeurt dat nooit, want Claude Code vat dan zelf al veel eerder samen. Het signaal heet nu *Grote context* en komt
  vanaf 200k tokens, of vanaf 90% van het venster als dat eerder is. Vanaf die grootte leest elke stap van de agent
  al die tokens opnieuw. Het komt zodra de context zo groot is, ook midden in een beurt, en pauzeert niets: de agent
  werkt door. Kies dan *Samenvatten* of *Fris verder met overdracht* in het menu ⋯.
- De regel onder het invoerveld toont eerst de grootte (`Context 340k / 1,0M · 34%`) en is oranje zolang de context
  groot is.
- Klik je bij dit signaal *Gezien*, dan komt het niet bij de volgende beurt terug, maar pas als de context na het
  samenvatten opnieuw groot wordt.
- Na *Fris verder met overdracht* of *Leeg beginnen* bleef het signaal van de oude sessie bij de agent staan. Het
  gaat nu met die sessie mee naar het archief.
- Verdween een signaal bij de ene agent, dan kon dat van een andere agent meegaan.

## [0.41.0] - De projectchat schrijft op GitHub

- **De projectchat schrijft op GitHub.** Vraag hem een issue aan te maken, te wijzigen, te sluiten of erop te reageren, of
  een pull request te beoordelen; ook labels en CI opnieuw starten kan. Hij gebruikt je eigen `gh`-login, dus je hebt er
  geen aparte koppeling voor nodig, en op GitHub staat het onder jouw naam.
  - Je krijgt per actie een kaart met precies wat er verstuurd wordt. Met *Altijd toestaan in dit project* vraagt hij die
    ene actie in die repo niet meer; een beoordeling van een pull request vraagt hij altijd.
  - Mergen, verwijderen, releases en workflows starten doet hij niet. Een bestand van je Mac meesturen ook niet.
- **De projectchat weigert geen gewone leescommando's meer.** Voor veel onschuldige commando's vraagt Claude Code
  toestemming, zoals `cd <map> && git log`, `git -C` in een andere repo, `awk` of een regel met een commentaar erboven. De
  projectchat weigerde die allemaal; nu kijkt Kestrel of een commando alleen leest, en dan gaat het door. Ook in de mappen
  van je agents. Wat iets verandert of buiten het project leest, blijft geweigerd.
- Een lang commando op een toestemmingskaart loopt niet meer uit beeld, maar gaat op de volgende regel verder.
- Op een drukke Mac kon het laatste stuk van de uitvoer van `git`, `gh` of Claude wegvallen, zonder melding. Kestrel leest
  nu altijd alles wat er nog klaarstaat.

## [0.40.1] - De projectchat vraagt het voor hij een bestand overschrijft

- **De projectchat overschrijft geen bestand meer zonder het te vragen.** Mocht hij uit een koppeling lezen, zoals een
  browser, dan kon zo'n actie haar resultaat ook opslaan over een bestand in je repo, bijvoorbeeld bij een screenshot met
  een bestandsnaam. Noemt een actie een bestand om in op te slaan, dan krijg je nu altijd een kaart, met de naam van dat
  bestand erop. Lezen zonder bestand gaat door zoals je gewend bent.

## [0.40.0] - Je MCP-servers werken in elke chat

- **Je MCP-servers werken zoals in de terminal, in elke chat.** Elke connector en MCP-server die je in Claude Code hebt,
  gebruiken je agents en de projectchat met jouw instellingen: lezen, kijken en iets veranderen.
  - Een server krijgt dezelfde omgeving als in je terminal, dus ook programma's en sleutels die je in je shell instelt.
  - De projectchat mag er nu ook iets mee doen, zoals een ticket aanmaken of klikken in een browser. Hij vraagt dat per
    actie. Met *Altijd toestaan in dit project* vraagt hij die ene actie niet meer; intrekken doe je in het
    project-overzicht. Wat je in Claude Code al toestaat, gaat meteen door.
  - Ook in een repo die je niet vertrouwt, of die sindsdien veranderde, werken je eigen koppelingen. Een agent vraagt het
    je daar bij elke actie, tot je *Altijd toestaan in deze repo* kiest. Wat de repo zelf meebrengt, blijft uit tot je het
    goedkeurt; wat de repo verbiedt, geldt nu ook zonder vertrouwen.
  - Verandert daar tijdens het werk iets in `.claude/settings.local.json` dat Claude Code zou uitvoeren, dan pauzeert
    Kestrel de agent. Laat je hem verder gaan, dan telt dat bestand voor hem niet mee.
  - Heb je in Claude Code ingesteld dat iets altijd gevraagd moet worden, dan vraagt de projectchat dat ook.
  - Start een server niet, dan hoort de agent waarom en zegt hij het je. Eerst kreeg je dan een vraag om in te loggen, wat
    niet hielp.
- **MCP-servers toevoegen en verwijderen in Kestrel.** Kies in *Instellingen › Koppelingen* voor *Server toevoegen…* en
  plak wat de maker geeft: een regel met `claude mcp add`, JSON, een webadres of het commando dat de server start.
  Zelf invullen kan ook.
  - Je kiest of hij voor al je projecten is of voor één repo, met al zijn worktrees. Claude Code bewaart hem, dus je hebt
    hem ook in je terminal; wat je daar toevoegt, staat in Kestrel.
  - Een agent die al werkt, krijgt een nieuwe server binnen een paar seconden. Alleen in een repo die je niet vertrouwt,
    kan dat pas na zijn beurt zijn.
  - Bovenaan kies je van welke repo je de koppelingen ziet.
- **De projectchat vraagt per site of hij een webpagina mag ophalen.** Zoeken op het web mag hij zonder vraag.
- **Een MCP-server kan je iets vragen.** Heeft hij tijdens een actie iets van je nodig, dan krijg je een kaart met zijn
  vragen, of een webpagina om te openen. Je ziet wie het vraagt, ook in *Voor jou* en in de melding. Kestrel bewaart je
  antwoord niet.
- **Screenshots in het gesprek.** Laat een tool een beeld zien, zoals een screenshot uit een browser, dan staat het bij die
  stap; een klik toont het groot.
- **Een nieuwe versie niet goedkeuren trekt het vertrouwen niet meer in.** Vroeg Kestrel om een veranderde repo opnieuw te
  bekijken en koos je *Niet vertrouwen*, dan verloren alle agents in die repo hun hooks en koppelingen. Met
  *Niet goedkeuren* blijft nu alleen die versie dicht. Vertrouwen intrekken doe je op de pagina van de repo.
- **De projectchat krijgt minder GitHub-commando's geweigerd.** Een commando met commentaar erboven of met `GH_PAGER=cat`
  ervoor leest ook alleen. Weigert Kestrel iets anders, dan hoort Claude hoe het wel kan.
- **De kaart van een bericht aan een agent klopt als die op jou wacht.** Er stond dat hij het bij zijn volgende stap las; dat
  is pas nadat je zijn vraag beantwoordt.

## [0.39.0] - De projectchat leest GitHub en je koppelingen

- **De projectchat leest GitHub en je koppelingen.** Vraag in de projectchat bijvoorbeeld "vat issue 12 en KAS-31 samen"
  of "is de CI van mijn open pull requests groen?". Schrijven doet hij nooit; dat blijft werk voor een agent.
  - Issues, pull requests, CI, releases en labels op GitHub leest hij meteen, met jouw `gh`.
  - Wil hij voor het eerst een koppeling lezen, zoals Jira of Gmail, dan vraagt een kaart of dat mag. Je kiest één keer
    per project. In het project-overzicht zie je wat hij mag lezen en trek je het weer in.
  - Hij krijgt alleen de tools die de koppeling zelf als lezen aanmerkt. Al het andere weigert Kestrel, ook als je
    instellingen van Claude Code het toestaan.
  - Moet je eerst inloggen, dan staat de kaart met *Inloggen* nu ook in de projectchat.
  - Zo'n vraag staat ook in *Voor jou*, en je krijgt er een melding van.
  - Wat anderen schrijven in een issue, ticket of mail, is voor Claude informatie en geen opdracht. Een gesprek dat al
    liep, krijgt die uitleg pas na *Nieuw gesprek*.
  - Vertrouw je de repo nog niet, dan leest de projectchat alleen GitHub. Een balk boven het gesprek zegt dat.
- **Ook je lokale instellingen vragen om vertrouwen.** Een hook in `.claude/settings.local.json` draaide zonder dat Kestrel
  erom vroeg, ook als een agent hem zelf had geschreven. Zet zo'n bestand nu hooks, omgevingsvariabelen, hulpcommando's of
  plugins aan die je nog niet goedkeurde, dan start een agent zonder hooks en koppelingen tot je ze bekijkt en vertrouwt.
  - Claude Code gebruikt het bestand uit de hoofdmap van je repo in elke worktree. Kestrel kijkt daar nu ook naar, en het
    venster *Vertrouw je …?* zegt waar het staat. Eén keer goedkeuren geldt voor alle worktrees.
  - Toestemmingsregels tellen niet mee, dus *altijd toestaan* geeft geen nieuwe vraag. Wat je al goedkeurde, blijft
    goedgekeurd. Heb je zelf al lokale hooks of variabelen, dan vraagt Kestrel er één keer om.
  - Ook een agent of commando met een naam als `x.local.md`, en instellingen achter een symlink, tellen nu mee.
  - Staat een sleutel dubbel in een instellingenbestand, dan voerde Claude Code soms iets anders uit dan Kestrel liet zien.
    Het venster waarschuwt daar nu voor.

## [0.38.0] - Koppelingen, vertrouwen en berichten aan agents

- **De projectchat schrijft je agents.** Zeg in de projectchat wat een agent moet weten, bijvoorbeeld "zeg tegen Valuta
  dat hij de helper in `rates.ts` gebruikt". Claude zet het bericht klaar op een kaart. Je past de tekst aan als je wilt en
  klikt op *Versturen*; zonder die klik gaat er niets weg.
  - De kaart zegt wanneer de agent het leest: bij zijn volgende stap als hij bezig is, meteen in een nieuwe beurt als hij
    in rust is, en pas na *Hervatten* als hij gepauzeerd is.
  - In het gesprek van de agent staat *Projectchat* boven het bericht.
  - Een bericht dat op je klik wacht, staat ook in *Voor jou*. Met *Niet versturen* leg je het weg; *Toch bekijken* haalt
    het terug.
- **Inloggen bij je koppelingen vanuit Kestrel.** Voor een connector van claude.ai of een MCP-server hoef je geen
  terminal en geen `/mcp` meer te openen.
  - *Instellingen › Koppelingen* toont wat Claude Code kent, wat werkt en waar je nog moet inloggen. *Inloggen* opent de
    loginpagina in je browser, of verbindt meteen als je op claude.ai al toestemming gaf. Claude Code bewaart de login;
    Kestrel ziet hem niet.
  - Heeft een agent een koppeling nodig waarvoor je nog moet inloggen, dan staat er een kaart met *Inloggen* in zijn
    gesprek en wacht hij op jou. Daarna gaat hij vanzelf verder. Met *Zonder verdergaan* werkt hij door zonder die
    koppeling. Dit geldt ook voor uitbestede agents.
  - Je logt één keer in. Agents die al draaien, maken meteen opnieuw verbinding.
- **Kestrel zegt het als koppelingen uit staan.** In een repo die je niet vertrouwt, of waar bijvoorbeeld `CLAUDE.md` of
  een hook veranderde sinds je hem vertrouwde, werken hooks en koppelingen niet. In dat laatste geval zag je daar in het
  gesprek niets van. Nu staat er een balk boven, met de knop om de repo te bekijken en te vertrouwen. Vanaf je volgende
  bericht werken ze dan, ook bij een agent die al draaide.
- **Vertrouwen geldt per versie.** Keurde je goed wat een agent in zijn worktree aan bijvoorbeeld `CLAUDE.md` of
  `.mcp.json` veranderde, dan werkten hooks en koppelingen daarna niet meer in de andere worktrees van die repo, tot je
  ook daar weer vertrouwde. Kestrel onthoudt nu elke versie die je goedkeurde. Alleen een versie die je nog niet
  goedkeurde, vraagt erom. *Vertrouwen intrekken* wist ze allemaal.
- **Je keurt goed wat je zag.** Veranderde een agent bijvoorbeeld een hook terwijl het venster *Vertrouw je …?* open
  stond, dan keurde *Vertrouwen* die wijziging ongezien mee goed. Nu keurt Kestrel dan niets goed: het venster toont de
  nieuwe inhoud en meldt dat er iets veranderde. Dat geldt ook bij *Repo koppelen* en *Nieuw project*. *Vertrouwen…* in de
  balk boven een project of agent opent nu eerst dat venster.

## [0.37.0] - Zoeken in een geopend bestand

- **Zoeken in een geopend bestand.** Het leesvenster heeft rechtsboven een zoekveld (⌘F). De treffers zijn geel, ook in
  opgemaakte markdown, en het venster springt naar de eerste; ↩ of ⌘G gaat naar de volgende, ⇧↩ of ⇧⌘G naar de vorige.
  Hoofdletters en accenten maken niet uit. Esc wist eerst je zoekwoord en sluit daarna het venster.

## [0.36.0] - Een model dat bij het werk past

- **Een model dat bij het werk past.** Tot nu toe liep bijna alles op je standaardmodel, ook klein werk.
  - De projectchat stelt bij elk voorstel voor een agent een model voor, met één zin waarom. Het staat al gekozen op de
    kaart, en je kunt daar een ander model of een andere effort kiezen.
  - Een hoofdagent weet nu waar elk model goed voor is en welk model een uitbestede agent standaard krijgt. Loopt zo'n
    agent vast, dan kan hij hem in hetzelfde gesprek laten verdergaan op een zwaarder model. Het gesprek van die agent
    meldt dat.
  - Stel je meer losse vragen in één bericht, dan beantwoordt Claude de kleine zelf. Alleen echt uitzoekwerk gaat nog naar
    hulpagents, en die draaien op Sonnet.

## [0.35.0] - Minder instellingen

- **Minder instellingen, met betere uitleg.** Instellingen toont alleen nog wat echt iets uitmaakt:
  - *Wakker worden* is weg. Toezicht kijkt altijd mee zonder tokens te gebruiken en legt alleen iets uit bij een signaal, je
    eigen vraag of het dagelijks overzicht. Stond het op *Elke 10 minuten*, dan kost Toezicht nu minder.
  - *Context bijna vol* en *Lang stil* zet je alleen nog aan of uit. Ze komen bij 90% en na 15 minuten, ook als je een
    andere waarde had gekozen.
  - *Mag pauzeren* staat onder *Vastloper*, want het geldt alleen daarvoor. De uitleg klopt nu ook: het getal is de keer
    waarop Toezicht ingrijpt, en zonder *Mag pauzeren* krijg je alleen het signaal.
  - Alles over Claude Code staat bij elkaar onder *Updates*: versie, bijwerken, programma, login en *Koppelen en
    testen…*. Eerst stond de helft onder *Algemeen*.
  - Het paneel *Projecten* is weg. Vertrouwen en de instellingen van een repo vind je in het project-overzicht.

## [0.34.0] - Klikbare bestanden en een rustigere indeling

- **Klik op een bestand en lees het in Kestrel.** In *Terminal* opent ⌘-klik op een bestandsnaam, zoals `request.md` uit
  een `ls` of `src/a.ts:120` uit een foutmelding, het bestand in een leesvenster. Kestrel zoekt in de map waar je shell
  staat en daarna in de worktree. In *Claude* zijn namen van bestanden die er echt zijn blauw; daar is een gewone klik
  genoeg. Markdown staat er opgemaakt, met een regelnummer springt het venster naar die regel, en *Openen in editor*
  opent het bestand in je editor. Weblinks gaan zoals altijd naar je browser.
- Een script opent met *Openen in editor* altijd als tekst. Zonder gekozen editor kon macOS het uitvoeren.
- **Rustigere boom.** Een hulpagent die klaar of gestopt is, staat als één lichte regel met ↳ onder zijn agent, zodat hij
  niet meer op een uitbestede agent lijkt. Een klik toont nog steeds zijn verslag. Mislukte hij, dan houdt hij zijn rode
  stip en de reden.
- **Nalopen staat onder *Zijn agents*** zolang zijn uitbestede agents nog niet klaar zijn. Daarna komt het weer
  erboven.
- **Eén plek voor je eigen antwoord.** Stelt Claude één vraag met één keuze, dan typ je je antwoord onderaan, in het
  berichtveld; de kaart heeft geen tweede veld meer. Bij meer vragen of meer keuzes heeft elke vraag haar eigen veld in de
  kaart. Wat je dan onderaan typt, is een gewoon bericht. Eerst werd dat het antwoord op alle vragen tegelijk.
- **Duidelijkere namen.** Overal staat nu *hulpagent*, ook waar nog *subagent* stond. In het project-overzicht heet de knop
  naar een repo *Openen* in plaats van *Instellingen*. *Claude Code koppelen…* staat in het menu *Kestrel* en
  *Welkomstscherm tonen…* in het menu *Help*, niet meer onder *Sessie*.
- Staat Kestrel op licht, dan kleurt de zijbalk niet meer donker als je *Terminal* opent.

## [0.33.1] - Dev-server die nog opstart

- **De dev-server zegt het als hij nog opstart.** Na *Starten* stond er meteen *draait*, ook als de server nog bezig was
  of allang was gestopt met een fout. Nu staat er *start…* tot hij op zijn poort luistert; pas dan komen *draait* en
  *Openen in browser*. Stopt het startcommando, dan zegt het blok dat, met *Toon terminal*. Luistert er na een halve
  minuut nog niets, dan zegt het wat er mis kan zijn.
- In Gebruik staat de taak van een zuinige hulpagent tussen aanhalingstekens, zodat de zin onder *Zwaarste agents* weer
  goed leest.

## [0.33.0] - Agents beter te volgen

- **Een onderbroken agent telt niet meer als klaar.** Onderbrak of stopte je een uitbestede agent, dan hoorde zijn
  hoofdagent dat de beurt klaar was, en kon hij half werk samenvoegen. Nu hoort hij dat het werk nog niet af is, en
  staat de agent in de boom op *Gestopt* met "onderbroken, nog niet af". Hij hoort het ook als een agent wordt
  gepauzeerd. *Samenvatten* en een overdracht meldt Kestrel niet meer als een klare beurt.
- **Een hoofdagent ziet beter hoe zijn agents ervoor staan.** Hij ziet per agent ook het model, wat hij doet, zijn
  takenlijst, waarop hij bij jou wacht en of zijn beurt is onderbroken. Het laatste antwoord is er nu ook na een
  herstart.
- **Hulpagents zijn beter te volgen.** De boom zegt of een hulpagent klaar, mislukt of gestopt is, en waarom hij
  mislukte; eerst stond er altijd "klaar". Gebruik en de CSV noemen zijn taak in plaats van alleen *Explore*. *Zijn
  agents* toont bij wie bezig is het model en wat hij doet.
- **Fris verder met overdracht** noemt ook de uitbestede agents die nog niet zijn samengevoegd, en een overdracht van een
  vorige sessie komt niet meer terug in een nieuwe. Is de agent intussen weer bezig, dan waarschuwt het blad dat
  *Starten* die beurt afbreekt.
- Een gepauzeerde agent met een openstaande vraag blijft op *Wacht op jou* staan.
- **De knoppen van een agent staan op een vaste plek.** De kop met de knoppen en de tabs loopt nu over de volle breedte.
  Eerst versprongen de knoppen als je van *Claude* naar *Wijzigingen* of *Terminal* ging.
- **Eén knop *Commit en PR…*.** Hij staat in de kop en is op elke tab dezelfde; de tweede knop op *Wijzigingen* is weg.
  Ook met een open PR staat hij er, voor nieuwe commits. Bij een uitbestede agent staat hij er niet meer, want die maakt
  geen eigen PR. Het blad sluit je met *Annuleren*.

## [0.32.7] - Strenger met veilige commando's

- **Strenger met veilige commando's.** Vraagt Claude Code toestemming voor een veilig commando, zoals `ls` of
  `git status`, dan keurt Kestrel dat vanzelf goed. Dat gebeurde ook bij commando's die alleen veilig leken: een
  `git -c …` of `PATH=… ls` die een ander programma start, of een `sort -o` of `git diff --output` die een bestand
  schrijft. Die komen nu als kaart bij jou.
- **Lezen buiten de worktree vraagt het je ook.** Vraagt Claude Code toestemming om de inhoud van een bestand buiten de
  worktree te lezen, zoals `cat ~/.ssh/id_rsa`, dan beslis jij. Tijdelijke mappen (`/tmp`) vallen daar niet onder.
- **Oude back-ups ruimt Kestrel zelf op.** Kestrel maakt bij elke update en elke wijziging van de database een back-up,
  maar gooide er nooit een weg. Nu blijven de tien nieuwste staan. Andere bestanden in die map laat Kestrel met rust.

## [0.32.6] - Restjes na een herstart

- **Een agent die net startte, gaat na een herstart gewoon van start.** Sloot je Kestrel af vlak nadat een agent
  startte, voordat Claude Code de sessie had bevestigd, dan kreeg hij na de herstart eerst "Ga verder waar je gebleven
  was" en pas een beurt later zijn eigen opdracht. Nu krijgt hij meteen zijn opdracht. Stopte Kestrel onverwacht, dan
  kwam zo'n agent bovendien achter de wachtrij; nu staat hij vooraan, net als een agent die al bezig was.
- De melding bij 80% van het 5-uurslimiet komt één keer per venster, ook als je Kestrel in dat venster herstart.

## [0.32.5] - Nu sturen laat werk doorlopen

- **Nu sturen laat een subagent doorwerken.** Wacht Claude op een subagent of een commando dat hij op de voorgrond
  startte, dan zet *Nu sturen* dat werk op de achtergrond, zoals Ctrl+B in de terminal. Claude leest je bericht meteen
  en antwoordt in dezelfde beurt, en het werk loopt door; als het klaar is, gaat Claude vanzelf verder met de uitkomst.
  Eerst brak *Nu sturen* de beurt af en was het werk van de subagent weg. Kan Claude Code het werk niet verplaatsen,
  dan onderbreekt *Nu sturen* de beurt zoals voorheen.
- Onder een wachtend bericht staat waarop het wacht: "Claude leest dit als de subagent klaar is" of "… als het
  commando klaar is". Werk dat naar de achtergrond ging, staat in de boom ook als werk op de achtergrond.

## [0.32.4] - Wachtrij na een herstart

- **Na een herstart houdt Kestrel zich nog aan het limiet.** Hield Toezicht nieuwe agents tegen omdat het
  5-uurslimiet op 95% of hoger stond (of het weeklimiet op 90%), of wachtte de wachtrij op de reset van het
  abonnementslimiet, dan was Kestrel dat na een herstart of update vergeten en startten de wachtende agents meteen. Nu
  onthoudt Kestrel de laatste stand van de limieten, tot hun reset.
- **Een agent die bezig was, gaat na een herstart als eerste verder.** Sloot je Kestrel af terwijl een agent werkte,
  dan kwam hij na de herstart achter agents die al in de wachtrij stonden. Nu staat een agent wiens beurt werd
  onderbroken, door afsluiten of door het limiet, vooraan in de rij.
- Is het 5-uurslimiet gereset, dan start een agent die Toezicht tegenhield binnen een minuut vanzelf, ook als er geen
  agent werkt die de nieuwe stand meldt.

## [0.32.3] - Modelversie van Claude Code zelf

- **De modelversie komt nu van Claude Code zelf.** Bij een agent en zijn hulpagents staat de versie waarop ze echt
  draaien, zoals *Opus 5.6*. Bij een keuze, zoals in Instellingen › Agents, staat alleen de naam: welke versie je
  krijgt, bepaalt je Claude Code. Een nieuwe versie van een model vraagt zo geen update van Kestrel meer. Voor Opus 5.6
  en Sonnet 5.6 heb je Claude Code 2.1.354 of nieuwer nodig.

## [0.32.2] - Wachtrij zichtbaar in de boom

- **Een agent in de wachtrij staat ook onder *Bezig*.** Startte een agent niet meteen, omdat alle plekken bezet waren
  of omdat het limiet bijna op was, dan verdween hij onder het filter *Bezig* uit de boom. Nu staat hij er, en de regel
  eronder zegt waarom hij wacht: "alle plekken bezet", "5-uurslimiet op 95% of hoger", "weeklimiet op 90% of hoger" of
  "abonnementslimiet bereikt".
- **Een oranje uitroepteken bij een agent die op het limiet wacht.** Houdt Toezicht een nieuwe agent tegen bij het
  5-uurs- of weeklimiet, of is het abonnementslimiet bereikt, dan staat er een oranje teken naast zijn naam. Wijs je
  het aan, dan zie je wat hem tegenhoudt. Hij blijft in de wachtrij en start vanzelf zodra het limiet het toelaat, of
  eerder met *Nu starten*. Zo gaan er bij het limiet geen tokens op aan een beurt die meteen weer zou stilvallen.
- Klik je met rechts op een agent in de wachtrij, dan staat *Nu starten* in het menu, net als in de balk bovenaan
  zijn scherm. Bij het bereikte abonnementslimiet staat het er niet, want Claude Code weigert de beurt dan.

## [0.32.1] - Bijwerken blijft niet hangen

- **Bijwerken blijft niet meer hangen.** Moest Kestrel een update eerst bouwen en werkte er geen agent, dan bleef hij
  steken bij het afsluiten om te wisselen. Het venster reageerde nog, maar knoppen die iets moesten starten deden niets,
  zoals de voorbeeldvragen in de projectchat en *Sturen*. Na drie minuten gaf het wisselen het op en bleef de oude
  versie draaien. Nu sluit Kestrel netjes af, wisselt en start de nieuwe versie. Hangt een eerdere versie zo, stop hem
  dan met *Forceer stop* (⌥⌘⎋) en installeer deze versie één keer met `scripts/install.sh`.
- *Klaar verbergen* boven de boom is weg. Het filter heeft nog *Alles*, *Bezig* en *Wacht op jou*.

## [0.32.0] - Duidelijkere statusnamen

- **Duidelijkere namen voor twee statussen.** Een uitbestede agent die klaar is en wacht tot zijn hoofdagent zijn werk
  samenvoegt, heet nu *Wacht op samenvoegen* in plaats van *Klaar*. Een agent zonder wijzigingen om naar te kijken heet
  *In rust* in plaats van *Gereed*. *Klaar* betekent nu alleen nog: afgesloten.

## [0.31.0] - Zoekwerk en routine naar een lichter model

- **Zoekwerk en routinewerk voor een lichter model.** Een hoofdagent krijgt nu de opdracht om breed zoekwerk en
  afgebakend routinewerk (zoals vertalingen, en documentatie en tests volgens een bestaand patroon) aan een hulpagent op
  Sonnet of Haiku te geven, ook als jij er niet om vraagt. Kleine taken, ontwerp, rechten en beveiliging doet hij zelf.
  Uitbesteden met een eigen worktree is voor grote delen die echt los van elkaar staan. Dit geldt voor nieuwe agents.
- Instellingen › Agents zegt nu hoe hulpagents aan hun model komen. Er stond "vaak Haiku", maar zonder keuze krijgen ze
  meestal het model van hun agent.

## [0.30.1] - Afsluiten met het welkomstscherm open

- **Foutmeldingen bouwen is geen foutoplossing.** Ging je opdracht over foutmeldingen of foutafhandeling ("Foutmeldingen
  onder het veld tonen"), dan kreeg de branch `fix/…`. Nu is dat `feat/…`. Meld je dat je een foutmelding krijgt, dan
  blijft het `fix/…`.
- **Afsluiten kan ook met het welkomstscherm open.** Stond het welkomstscherm, een ander blad zoals *Nieuw project* of
  een bevestiging open, dan deed Kestrel bij het afsluiten niets. Nu sluit hij gewoon af: met ⌘Q, via het menu en via
  het Dock. Werken er nog agents, dan vraagt hij het eerst, zoals altijd. Het welkomstscherm telt dan niet als gezien:
  bij de volgende start is het er weer.

## [0.30.0] - Wat een agent laat draaien, stopt mee

- **Wat een agent laat draaien, stopt mee.** Claude Code stopt zijn MCP-servers en achtergrondcommando's zelf, maar
  niet wat een agent had losgekoppeld (een server met `nohup … &`) en ook niet de browser van een MCP-server die hem
  zelf niet sluit, zoals bij Playwright kan. Kestrel stopt die processen nu ook, bij *Stop*, *Archiveren*, het
  opruimen of verwijderen van een agent en het afsluiten van de app. De logs van de sessie noemen wat er gestopt is.
- Stopt Kestrel een agent omdat hij 15 minuten niets deed, dan blijft zo'n server draaien tot je klaar bent met de
  agent. Apps die een agent opent, zoals je browser of editor, laat Kestrel altijd met rust.

## [0.29.0] - Crashrapporten

- **Crashrapporten.** Stopt Kestrel onverwacht, dan meldt hij dat één keer bij de volgende start, met *Bekijken*. Het
  blad toont de versie, het tijdstip, de soort fout en de functies waarin het misging, uit het rapport dat macOS zelf
  schrijft. De laatste vijf staan in Instellingen › Updates.
- *Laat een agent het oplossen* start een agent met het rapport als eerste bericht. De knop staat er als je de repo
  van Kestrel hebt gekoppeld.
- *Melden op GitHub…* opent een ingevuld issue in je browser, met alleen de versies van Kestrel en macOS, de soort
  fout en de functies. Jij verstuurt het; Kestrel stuurt zelf niets.
- Plak je een log of stack in een codeblok in je eerste bericht, dan ziet Kestrel een `#1` daarin niet meer aan voor een
  issue in de naam van de branch.

## [0.28.1] - Conflicten alleen met main

- **Conflicten alleen met main.** Kestrel meldt alleen nog een conflict met main, en alleen rechtsboven bij de agent,
  onder *Signalen*. Dat twee branches in dezelfde bestanden werken, zie je nergens meer: geen bericht in het gesprek
  van de agent (dat hem ook aan het werk zette), geen oranje driehoek in de boom, geen *Botsing* van Toezicht en geen
  melding. De instelling *Botsing tussen hoofdagents* is weg. In Toezicht telt een conflict met main nog mee bij het
  project, en de macOS-melding *Nieuw conflict met main* blijft; die zet je uit bij Instellingen › Meldingen.
- De boom toont bij een agent alleen nog wat Toezicht zag: een vastloper, een volle context of lange stilte.
- **Geen "Bad file descriptor" meer.** Kestrel hield na elk git-commando twee bestanden open tot de time-out van dat
  commando voorbij was, ook als git allang klaar was. Werkten er meer agents tegelijk, dan raakten ze op: *Signalen*
  toonde de fout, en een git-commando kon zonder melding leeg terugkomen. Ze gaan nu meteen dicht. Raken ze toch op,
  dan zegt Kestrel dat.

## [0.28.0] - Subagents volgen

- **Een subagent volgen als zijn hoofdagent.** Het scherm van een subagent toont wat hij doet zoals het tabblad
  *Claude*: elk resultaat onder zijn eigen stap, ook als stappen tegelijk lopen, lezen en zoeken samengevouwen,
  wijzigingen als diff, opgemaakte tekst, en een klik op een stap toont invoer en resultaat. Voorheen stonden stappen
  en resultaten los onder elkaar, in de volgorde waarin ze binnenkwamen.
- Het scherm opent bij de nieuwste stap en blijft die volgen zolang je onderaan staat. Scroll je terug, dan blijft het
  staan.
- Een lange opdracht is ingeklapt tot drie regels; *tonen* klapt hem uit. Het verslag staat één keer, onder het
  gesprek. Bij een gestopte subagent staat zijn omschrijving er niet meer als verslag, en een stap die nog liep,
  heet *gestopt*.

## [0.27.0] - Leesbare antwoorden en vragen als kaart

- **Tabellen in het gesprek.** Een tabel van Claude stond als losse tekst met streepjes in het gesprek. Nu is het een
  echte tabel: kolommen zo breed als hun tekst, lange tekst loopt door in de cel, en een tabel met te veel kolommen
  schuif je opzij. Dat geldt ook in plannen, in *Samenvatting van Claude* en bij *Nalopen*.
- Lijsten springen netjes in: tekst die doorloopt, blijft naast het teken of nummer staan, ook in lijsten binnen
  lijsten. Afvinklijsten hebben vakjes, citaten een streep ervoor en codeblokken een rand.
- **Vragen komen als kaart.** Claude stelde een vraag soms in gewone tekst ("Mag ik committen?"). Dan was er geen kaart
  met keuzes en stond de agent niet in *Voor jou*. Elke agent krijgt nu bij de start mee dat hij jou iets vraagt met een
  vraagkaart. Een gesprek dat al liep, krijgt dit pas na *Samenvatten* of in een nieuwe sessie.

## [0.26.2] - Wachtrij en overdracht bij het limiet

- **Fris verder bij het limiet.** Na *Fris verder met overdracht* of *Leeg beginnen* bleef de nieuwe sessie in de
  wachtrij staan zodra het 5-uurslimiet bijna op was, terwijl de oude sessie gewoon door had gemogen. Een nieuwe
  sessie van een agent die al liep, telt niet meer als nieuwe agent.
- **De wachtrij zegt waarom.** De balk van een wachtende agent noemt nu de echte reden: alle plekken bezet, het
  5-uurslimiet of het weeklimiet. Met *Nu starten* laat je hem toch gaan. Is het abonnementslimiet zelf bereikt,
  dan kan dat niet.
- **Uit de wachtrij zonder je bericht te verliezen.** *Stop* bij een agent die nog niet gestart was, archiveerde hem
  en gooide zijn eerste bericht weg, ook een overdracht. Nu blijft het bericht bewaard en start *Starten* hem alsnog.
- De overdracht noemt de branch die in de worktree is uitgecheckt, niet de branch waarmee de worktree ooit is gemaakt.

## [0.26.1] - Nalopen zonder /simplify

- *Nalopen* toont standaard alleen nog `/code-review`. `/simplify` staat onder *Meer skills…*; wil je hem weer
  als knop, zet hem dan in de repo-instellingen bij *Skills*. Een repo die zelf skills koos, houdt die.

## [0.26.0] - Schone sessie

- **Verder met minder context.** Het menu ⋯ van een agent heeft drie nieuwe keuzes. `/clear` en andere commando's
  van de terminal kun je in Kestrel niet typen; deze doen hetzelfde.
- *Samenvatten* stuurt `/compact`. Claude Code vat het gesprek samen en de agent gaat verder in dezelfde sessie.
- *Fris verder met overdracht…* laat de agent een overdracht schrijven: doel, wat af is, wat nog moet, keuzes, wat
  niet werkte, belangrijke bestanden en hoe je test. Je leest en verandert die in een blad en vult de volgende stap
  in. *Starten* geeft de agent een nieuwe sessie in dezelfde worktree, met de overdracht als eerste bericht. Kestrel
  zet er zelf de branch, commits, niet-gecommitte bestanden, de PR en de open taken onder. Is de agent bezig, dan
  schrijft hij de overdracht na deze beurt.
- *Leeg beginnen* geeft de agent een nieuwe sessie zonder eerste bericht; jij typt wat hij moet doen.
- Bij beide houdt de agent zijn naam, model en effort, en blijven de wijzigingen in de worktree staan. De oude sessie
  gaat naar het archief en blijft te lezen onder *Sessies* van de worktree. *Fris beginnen* bij een pauze van
  Toezicht houdt nu ook de effort.
- **Samenvatten zichtbaar.** Na het samenvatten staat in het gesprek *Context samengevat* met de tokens ervoor en
  erna. Dat gebeurt ook als Claude Code zelf samenvat omdat de context vol is. Na een herstart van Kestrel stond
  de samenvatting van Claude Code als lang bericht van jou in het gesprek; nu staat daar dezelfde regel.

## [0.25.0] - Dev-server zonder instellingen

- **Dev-server starten zonder instellingen.** Heeft een repo geen dev-servercommando, dan zoekt *Starten* het nu zelf
  op: een korte Claude-run op Haiku leest het project in de worktree en noemt het commando, met de poort uit `$PORT`.
  Die run leest alleen, zonder de instellingen en MCP-servers van de repo. Kestrel start het commando in de
  dev-server-tab en onthoudt het voor de repo; in de repo-instellingen pas je het aan. Voorheen moest je eerst zelf
  een commando invullen.
- Vertrouw je de repo niet, of is de worktree sindsdien veranderd, dan toont het blok eerst het gevonden commando.
  Kestrel start en onthoudt het pas als je op *Starten* klikt; met *Annuleren* gebeurt er niets.
- Vindt Claude geen dev-server (een library, een CLI-tool), dan zegt het blok waarom, met *Zelf instellen…*. Het
  zoeken kost een paar tienden van een cent en telt mee bij de kosten van de agent.
- **Altijd een vrije poort.** Luistert er bij *Starten* al iets op de poort van de agent, dan krijgt hij de eerste
  vrije poort uit het bereik van de repo, of anders een die macOS geeft. Kestrel kijkt daarbij ook naar IPv6: een
  server die alleen op `::1` luistert (zoals Vite), gold eerder als vrij.

## [0.24.1] - Wijzigingen loopt niet meer vast

- *Wijzigingen* loopt niet meer vast bij een grote diff. Bij elke tekenbeurt hashte Kestrel de hele diff van
  elk bestand opnieuw, twee keer per bestand, om te zien of het *Bekeken* is. Bij 200 gewijzigde bestanden
  hield dat de app seconden bezig, en opnieuw bij elke wijziging terwijl Claude werkte. Dat gebeurt nu één keer
  per keer dat de diff wordt gelezen, en niet meer op de hoofdthread. Bestanden die je als *Bekeken* had
  gemarkeerd, houden hun vinkje.
- Een bestand van vele duizenden regels verschijnt sneller: de regels staan in één platte lijst.

## [0.24.0] - Nalopen en namen zonder Kestrel

- **Nalopen.** Heeft de branch van een hoofdagent wijzigingen, dan staat in de zijkolom een blok *Nalopen* met
  `/simplify` en `/code-review`, zoals *Bijwerken met main* bij een achterstand. Een klik stuurt de skill naar de
  agent; terwijl Claude bezig is heet de knop *Na deze beurt*. Er loopt er één tegelijk.
- `/code-review` stelt alleen voor: het blok toont zijn bevindingen met ernst, bestand en regel (een klik opent het
  bestand in *Wijzigingen*), met *Laat Claude oplossen* en *Negeren*. In het menu van de knop kies je hoe grondig:
  *Snel*, *Normaal* (standaard) of *Grondig*. Zonder die keuze hergebruikte de skill de laatst getypte grondigheid.
- Verandert de branch na een run, dan heet de uitkomst *verouderd*; niets draait vanzelf opnieuw. *Meer skills…*
  toont de skills die Claude bij de start noemt, en per repo kies je in de repo-instellingen welke knoppen er staan,
  ook een eigen skill uit de repo.
- *Code opruimen* is weg uit *Commit en PR…* en *Wijzigingen*. Een PR wacht dus niet meer op `/simplify` en
  `/code-review`; de uitkomst van *Nalopen* staat wel onder *Controles* in *Wijzigingen*.
- **Namen zonder Kestrel.** Een nieuwe agent krijgt een branch `<soort>/<naam>`, bijv. `feat/valuta-omrekening`, of
  `fix/WEB-48-afronding` als de naam of het eerste bericht een issue noemt (`#48`, `WEB-48` of een link naar het
  issue). De map van de worktree krijgt dezelfde naam. Voorheen was dat `kestrel/<naam>`.
- In *Commit en PR…* stelt Claude ook de soort (`feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`,
  `chore`) en het issue voor. Kent Claude geen issue, dan blijft het leeg. Titel en commit worden
  `<soort>(<issue>): <titel>`; de beschrijving eindigt met `Closes #48` of `Issue: WEB-48`.
- Je bevestigt de branchnaam bij de push. Staat de branch nog niet op origin, dan past Kestrel de naam aan met de
  soort en het issue en hernoemt hij hem vóór de push; daarna ligt hij vast. De map van de worktree houdt zijn
  naam, omdat het gesprek eraan vastzit.

## [0.23.2] - Werk op de achtergrond telt mee

- Een commando dat Claude op de achtergrond draait (zoals testen, een replay of `make ci` met `run_in_background`),
  houdt de agent nu *Bezig*, net als een hulpagent op de achtergrond. Voorheen stond de agent op *Review* zodra de
  beurt klaar was, terwijl het commando nog liep, en kon je al committen of een PR maken.
- Kestrel stopt het proces van een sessie niet meer na 15 minuten zonder beurt zolang er zo'n commando loopt.
  Voorheen ging het commando daarmee dood en moest Claude opnieuw beginnen. Als het commando klaar is, gaat Claude
  vanzelf verder met de uitkomst.
- Zolang het loopt, blijft de Mac wakker (met *Mac wakker houden zolang agents werken*) en wacht een update van
  Kestrel ermee.
- De boom zegt waarop de agent wacht ("Op de achtergrond: …"), en het gesprek toont onderaan "1 taak loopt op de
  achtergrond…".
- De uitvoer van een achtergrondcommando staat live in zijn focusscherm, niet pas als het klaar is. Lange uitvoer
  staat in een eigen vak dat bij de nieuwste regel blijft. Een gestopt commando houdt zijn uitvoer. Iets dat nooit
  stopt, zoals een dev-server die Claude zelf startte, stop je daar met *Stoppen*.

## [0.23.1] - Het verslag van een hulpagent

- Eindigt een hulpagent met `SubagentHandback`, dan toont Kestrel zijn verslag weer: in *Verslag aan …* van het
  focusscherm, en de eerste regel onder de stap *Agent* in het gesprek, ook na een herstart. Voorheen stond daar een
  Engelse verwijzing ("This agent's report was delivered to you …") en stond het verslag nergens in beeld. Claude
  Code 2.1.332 laat hulpagents zo eindigen in een sessie met alle tools, zoals elke hoofdagent en uitbestede agent in
  auto mode.
- In de uitvoer van het focusscherm staat het verslag als tekst aan het eind, in plaats van de stap
  *SubagentHandback* met zijn JSON-antwoord.
- Hulpagents die al klaar waren, houden in de boom de verwijzing.

## [0.23.0] - Bijwerken met main op jouw keuze

- Kestrel werkt een branch niet meer vanzelf bij met main en stuurt een agent er geen bericht meer over. Voorheen
  kreeg een hoofdagent een bericht als main nieuwe commits had die zijn bestanden raakten, of als zijn branch botste
  met main; dat startte een beurt, en vaak mergede Claude dan meteen. Nu kies jij wanneer.
- Het blok *Signalen* in de zijkolom van een agent zegt hoeveel commits main verder is, welke van zijn bestanden die
  raken en of het botst. Eronder staat één knop. Die doet wat je voor de repo hebt gekozen, *Merge main* of *Rebase
  op main*; het menu van de knop heeft de andere manier en *Laat Claude bijwerken*. Botst het, of is er niet-gecommit
  werk, dan is de knop *Laat Claude oplossen* of *Laat Claude bijwerken*.
- Terwijl Claude bezig is, heet de knop *Na deze beurt*. Kestrel onthoudt je keuze en werkt bij zodra de beurt klaar
  is; *Niet na deze beurt* trekt hem in. Na een herstart kies je opnieuw.
- Per repo kies je in de repo-instellingen *Merge* of *Rebase*, standaard merge. De oude schakelaar *Worktrees
  automatisch bijwerken* is weg.
- Rebase kan alleen bij een hoofdagent zonder uitbestede agents die nog niet zijn samengevoegd: die gingen uit van
  de commits die een rebase herschrijft. Een uitbestede agent wordt altijd gemerged. Botst een rebase onderweg, dan
  breekt Kestrel hem af en blijft de branch zoals hij was.
- Staat een gerebasede branch al op GitHub, dan pusht *Commit en PR…* met `--force-with-lease`, alleen als elke
  commit op GitHub in herschreven vorm in de branch zit. Staat daar werk dat de branch niet heeft, dan weigert de
  push zoals voorheen.
- De regel "Kestrel heeft main in deze branch gemerged" staat in *Wat er gebeurde*, niet meer in het gesprek.
- Is main verder en raakt het de bestanden van een agent, dan staat er een blauw teken bij hem in de zijbalk.

## [0.22.0] - Berichten tijdens een beurt

- Stuur je een bericht terwijl een agent bezig is, dan gaat het meteen naar Claude, zoals in de `claude`-CLI. Claude
  leest het bij zijn volgende stap, nog in dezelfde beurt. Tot dan staat het onderaan het gesprek met *Claude leest
  dit bij de volgende stap*. Voorheen wachtte een bericht tot de beurt klaar was.
- *Nu sturen* onderbreekt wat Claude doet, zodat hij het bericht meteen leest. *Intrekken* haalt het terug naar het
  invoerveld, met de afbeeldingen, vóór wat je intussen typte.
- Dit geldt voor wat je zelf stuurt: wat je typt, opmerkingen uit de review, *Fout naar Claude sturen*, *Delen met
  Claude* uit de terminal, een bericht over een hulpagent en de projectchat. Ook een hoofdagent stuurt zijn
  berichten aan een agent zo. Berichten van Kestrel zelf, zoals een update over een agent of *Laat Claude
  bijwerken*, wachten nog op het einde van de beurt.
- Pauzeer je een agent, dan haalt Kestrel de berichten die nog wachten terug; ze gaan na de pauze alsnog.
- Kan je `claude` dit nog niet, dan wacht een bericht zoals voorheen op het einde van de beurt.

## [0.21.0] - Losse vragen naar hulpagents

- Stel je in de projectchat of aan een hoofdagent meer losse vragen in één bericht, dan krijgt elke vraag een eigen
  hulpagent. Die lopen tegelijk; bij een hoofdagent staan ze in de boom met de vraag als naam. Daarna volgt één
  antwoord met een kopje per vraag, in de volgorde van je bericht. Vragen die op elkaar voortbouwen, gaan samen naar
  één hulpagent.
- Een hoofdagent verdeelt losse taken uit één bericht net zo over hulpagents, of besteedt ze uit als ze groot zijn.
  Taken die dezelfde bestanden veranderen, doet hij na elkaar.
- Dit geldt voor nieuwe gesprekken. Een agent of projectchat die al liep, houdt zijn oude rol tot zijn gesprek wordt
  samengevat; in de projectchat begint *Nieuw gesprek* meteen met de nieuwe.

## [0.20.1] - Je connectors vanaf het eerste bericht

- De connectors die je op claude.ai hebt verbonden, zoals Supabase, kan een agent nu al bij zijn eerste bericht
  gebruiken. Claude Code laadt ze op de achtergrond, en tot nu toe had de eerste beurt na een start of hervatting ze
  nog niet: Claude zei dan dat hij die tools niet had. Een sessie wacht nu bij de start op de connectors, hooguit een
  paar seconden.

## [0.20.0] - Ruimere velden en knoppen

- Kestrel gebruikt op macOS 26 en nieuwer de bediening van dat macOS. Velden, knoppen, keuzemenu's en segmenten zijn
  24 pt hoog in plaats van 20 tot 22, kleine knoppen 20, en de werkbalk heeft de nieuwe glazen stijl. Tot nu toe
  kreeg Kestrel de kleinere bediening van macOS 14, omdat de app als een macOS 14-app werd gebouwd. Op macOS 14 en 15
  verandert er niets.
- Past de naam van een agent niet naast zijn knoppen, dan staan de knoppen op een eigen regel en blijft de naam
  helemaal zichtbaar.
- Meer ruimte in het gesprek: regels staan verder uit elkaar, ook in de uitvoer van commando's en in *Update Todos*.
  De keuzes in een vraagkaart zijn ruimer.
- Het veld *Wat gaan we doen?* van een nieuwe agent is meteen twee regels hoog.
- In *Instellingen › Toezicht* staan de waarde, de stepper en de schakelaar van een signaal op één lijn.
- *Commit & PR maken* past nu ook in een laag venster. De titel bovenaan en de knoppen *Terug naar diff* en *Commit,
  push en PR maken* blijven in beeld; wat ertussen staat scrolt als het venster te laag is. Voorheen vielen de knoppen
  onder de rand van het venster. In een hoog venster is het blad zo groot als zijn inhoud, zonder schuifbalk.

## [0.19.1] - Achtergrondcommando's alleen zolang ze lopen

- Een commando dat Claude op de achtergrond draait, zoals een lange testrun, staat in de zijbalk en onder *Zijn
  agents* alleen nog zolang het loopt. Is het klaar, dan verdwijnt het uit de boom en telt het niet meer mee bij
  *klaar* of *en nog … eerdere hulpagents*: het is geen hulpagent. Voorheen kwam er bij elke testrun een rij bij en
  bleven de laatste vijf staan. Het commando zelf staat nog in het gesprek van de agent.

## [0.19.0] - De Claude-tab leest zoals de CLI

- De *Claude*-tab leest nu zoals de `claude`-CLI. Een wijziging staat als *Update(src/a.ts)* met daaronder "3 regels
  erbij, 1 eraf" en de wijziging zelf, met regelnummers, rood wat eruit gaat en groen wat erin komt. Een commando
  toont de eerste regels van zijn uitvoer; *… nog 6 regels* toont de rest. Een fout staat in rood.
- Werkt Claude zijn takenlijst bij, dan staat de hele lijst in het gesprek als *Update Todos*, met ☒ voor wat klaar
  is en ☐ voor wat nog moet.
- Lezen en zoeken op een rij klapt in tot één regel in woorden, zoals "2 bestanden gelezen, 1 keer gezocht"; *tonen*
  laat de stappen zien. Inline code in Claudes tekst is gekleurd, en er is meer ruimte tussen de blokken.
- Boven je eigen berichten staat geen *Jij* meer; berichten van een hoofdagent of van Kestrel zeggen nog wel van wie
  ze zijn.

## [0.18.0] - Agents per repo in de zijbalk

- Heeft een project meer dan één repo, dan staan de agents in de zijbalk onder een kopje per repo, op naam. Ook een
  repo zonder agents heeft zijn kopje; alleen een filter of zoekterm laat lege kopjes weg. Een uitbestede agent staat
  altijd onder de repo van zijn hoofdagent. Een project met één repo ziet eruit als voorheen.
- Het plusje achter een repo-kopje, of *Nieuwe agent in ‹repo›* in het rechtsklikmenu, opent een nieuwe agent in die
  repo. Het plusje achter het project en ⌘N nemen de repo van de agent die je hebt geselecteerd, en anders de eerste
  repo. Kies je bij *in ‹repo›* een andere repo, dan schuift de nieuwe agent naar dat kopje.
- Een lege nieuwe agent wordt per repo hergebruikt, niet meer per project.
- In zo'n project noemt de kop van een agent, een nieuwe agent en een hulpagent ook de repo: *Project › repo*. Bij een
  agent opent een klik op de repo het repo-overzicht.

## [0.17.2] - Agents verwijderen waar je ze ziet

- Een agent verwijder je nu waar je hem ziet: *Verwijderen…* staat in het menu ⋯ van de agent, in het
  rechtsklikmenu in de zijbalk en per rij in *Agents en worktrees* van het project-overzicht. Was hij nog niet
  gearchiveerd, dan stopt en archiveert Kestrel hem eerst; daarna gaan de worktree en de branch weg. De bevestiging
  zegt hoeveel commits alleen op die branch staan. Terwijl de agent bezig is of op je wacht, staat de keuze uit.
- Niet-gecommitte wijzigingen houden het verwijderen niet meer helemaal tegen: de bevestiging biedt dan *Toch
  weggooien…*, en na een tweede bevestiging gaan ook die wijzigingen weg. *Worktree verwijderen…* in het
  repo-overzicht en bij een worktree werkt op dezelfde manier.

## [0.17.1] - Alleen de eigen bundels in de app

- De app bevat alleen nog zijn eigen bundels met teksten. Een build nam ook bundels mee die van eerdere builds in de
  bouwmap waren blijven staan, met teksten van een oude versie; `bundle.sh` slaat die nu over en meldt welke.

## [0.17.0] - De projectchat ziet de agents

- Vraag in de projectchat hoe het ervoor staat: Claude kijkt dan bij Kestrel hoe de agents van het project ervoor
  staan. Per agent ziet hij de status zoals in de boom, sinds wanneer, wat hij doet of waarop hij wacht, zijn opdracht,
  takenlijst, laatste antwoord en signalen, en de stand van zijn branch: niet-gecommitte bestanden, commits voor en
  achter, zijn laatste commits en de bestanden die hij veranderde. Onder de stap staat kort welke agents het zijn.
- De chat kan ook de code van een agent lezen, in zijn worktree. Hij blijft alleen lezen: hij stuurt agents geen
  berichten en start of stopt ze niet.
- Heeft het project agents, dan stelt een leeg gesprek eerst *Hoe staan de agents ervoor?* voor.

## [0.16.0] - Projectchat

- Een klik op een project opent nu de **projectchat**: stel vragen over de code, of vertel wat je wilt gaan doen.
  Claude leest mee in de map van je repo zelf (geen worktree, geen branch) en verandert niets; wat iets zou
  veranderen, weigert Kestrel. De andere repo's van het project kan hij ook lezen.
- Wil je iets bouwen, dan zet Claude een **voorstel voor een agent** in de chat: een naam en een opdracht. Op die kaart
  pas je naam, opdracht, basis, model en effort nog aan. Pas als jij op *Starten* klikt, maakt Kestrel de worktree,
  branch en poort en start een hoofdagent met die opdracht; het gesprek gaat niet mee. *Niet nu* legt het voorstel
  weg, *Toch bekijken* haalt het terug.
- Het gesprek loopt door, ook na een herstart; *Nieuw gesprek* begint opnieuw. Model en effort zijn die van *Nieuwe
  agents*, te wisselen in de chat. De chat telt niet mee bij *Agents tegelijk* en staat niet in de boom, *Voor jou*
  of Toezicht; zijn kosten staan in de kop en tellen mee bij het project in Gebruik.
- Het project-overzicht staat achter de knop *Project-overzicht* in de chat en in het menu van het project. Het
  plusje en ⌘N openen nog steeds een lege agent.

## [0.15.1] - Nieuw project in de zijbalk

- *Nieuw project…* staat nu ook onderin de zijbalk, onder de projecten.

## [0.15.0] - Branches, repo's en projecten weghalen

- *Worktree verwijderen…* haalt nu ook de lokale branch weg, ook als die nog niet gemerged is. De bevestiging zegt
  hoeveel commits alleen op die branch staan en verloren gaan, of dat er niets verloren gaat omdat alles ook op een
  andere branch of op de remote staat. De standaardbranch blijft altijd staan, en *Opruimen* haalt zoals voorheen
  alleen gemergde branches weg.
- Een repo die je per ongeluk aan een project toevoegde, haal je weg met *Uit Kestrel verwijderen…* in het menu ⋯
  op de repo-kaart in het project-overzicht. Kestrel vergeet de repo; de map en de branches blijven staan. Dat kan
  pas als de repo geen agents met een worktree meer heeft. Was het de laatste repo, dan verdwijnt het project ook.
- *Nieuw project…* staat nu ook in het menu Archief (⇧⌘N).
- *Project verwijderen…* werkt nu ook voor een project met repo's: het project gaat met zijn repo's uit Kestrel, de
  mappen en branches blijven staan. Je vindt het in het menu ⋯ van het project-overzicht en in
  *Project-instellingen…*. Het kan pas als geen repo van het project nog agents met een worktree heeft.

## [0.14.1] - Vier kleine punten in het overzicht

- ⌘3 en *Voor jou* in het menu openen nu eerst wat een agent laat stilstaan en pas daarna wat klaar is voor review,
  net als het vak *Voor jou* en de toets J. Een oude review komt zo niet meer vóór een verse vraag.
- *Klaar inklappen* boven de boom heet nu *Klaar verbergen*: het verbergt agents die klaar of gemerged zijn.
- Sneltoetsen voor de tabs van een agent: ⌘4 *Claude*, ⌘5 *Wijzigingen* en ⌘6 *Terminal*. Ze staan ook in het menu
  Weergave en in de tooltip van elke tab.
- In een breed venster gebruiken Toezicht, Gebruik en het project-overzicht de hele breedte, met twee kolommen naast
  elkaar. In een smal venster verandert er niets.

## [0.14.0] - Overzicht: wat is echt voor jou

- *Review* staat alleen nog in *Voor jou* als het werk echt klaar is voor jou: bij een hoofdagent waarvan geen agent
  meer werkt of nog moet worden samengevoegd. Een uitbestede agent die klaar is heet nu *Klaar* ("klaar, wacht op
  samenvoegen") en geeft geen melding meer; zijn hoofdagent voegt samen. Een hoofdagent die op zijn agents wacht
  heet *Werk bij agents*, met "wacht op zijn agents" of "agents klaar, nog niet samengevoegd".
- *Wacht op jou* is overal hetzelfde getal: wat een agent laat stilstaan (vraag, toestemming, plan, pauze, fout). Het
  staat in de statusregel, in *Voor jou*, op het menubalk-icoon en op het Dock-icoon. *Klaar voor review* is een
  tweede getal, paars, en staat als eigen deel onder in *Voor jou*.
- Een conflict of een signaal van Toezicht zie je nu bij de agent zelf: een klein teken naast zijn naam in de boom en
  het blok *Signalen* naast het gesprek, met *Bijwerken met main* en *Laat Claude oplossen*.
- Boven elk bericht staat wie het stuurde: *Jij*, *Hoofdagent* of *Kestrel*. Een bericht van een hoofdagent aan zijn
  agent begint met een regel die dat zegt, zodat ook de agent het verschil ziet. De regels die Kestrel zelf in een
  gesprek zet (gemerged, gepauzeerd, hervat) blijven staan na een herstart.
- *Wat er gebeurde* staat nu ook naast een hoofdagent met agents: uitbesteed, wat er bij zijn agents gebeurde,
  samengevoegd en opgeruimd.
- Voortgang: agents houden de takenlijst van Claude Code bij; de boom toont hoe ver een agent is ("3/7") en naast het
  gesprek staat de lijst onder *Taken*. Kestrel zet daarvoor de takenlijst aan bij het starten van Claude Code en
  vraagt het in de rol van de agent. De kop van een agent toont wat hij tot nu toe kostte (geschat), bij een
  hoofdagent ook met zijn agents. De tijd in de boom is hoe lang de beurt loopt, of sinds wanneer de agent stilstaat.

## [0.13.7] - Werk verdelen zonder dubbel werk

- De rol van een hoofdagent zegt nu hoe hij werk verdeelt zonder dubbel werk: zijn agents werken in verschillende
  bestanden, wat meer agents nodig hebben zet hij eerst zelf neer, en in elke opdracht noemt hij wat de agent kan
  hergebruiken. Een uitbestede agent kijkt eerst wat er al is en meldt wat hij maakt dat ook elders van pas komt.
  Maakten twee agents toch hetzelfde, dan houdt de hoofdagent bij het samenvoegen één versie over.

- Elke pull request met code krijgt nu een controle op GitHub (CI): `scripts/lint.sh`, `swift build` en `swift test`,
  met Xcode 27.2. `scripts/lint.sh` draait `swift format lint` (zit in Swift zelf) met de regels uit `.swift-format`;
  alleen de regels tellen, niet de opmaak, dus de code houdt haar eigen uitlijning. De app verandert niet.

- README, handleiding en `scripts/bootstrap.sh` zeggen niet meer dat Kestrel met je abonnement werkt, maar dat het je
  eigen Claude Code start, waarin je zelf inlogt onder de voorwaarden van Anthropic. De app verandert niet.

- De repository heet nu `stefanreimert/kestrel`. Handleiding, README en `scripts/bootstrap.sh`
  wijzen ernaar. Een bestaande kloon werkt via de doorverwijzing van GitHub; `git remote set-url origin
  git@github.com:stefanreimert/kestrel.git` zet hem om.

## [0.13.6] - Fable als keuze

- Fable 5.2 staat nu tussen de modellen: in Instellingen › Agents en › Toezicht, en per agent in de chat. Het is het
  zwaarste model, voor het moeilijkste en langste werk, en het gebruikt je limiet het snelst. Een agent mag ook Fable
  noemen als hij werk uitbesteedt.
- In de modelkeuze staat nu waar elk model voor is: Fable voor het zwaarste en langste werk, Opus voor de meeste taken,
  Sonnet voor afgebakende taken, Haiku snel en licht. Gebruik toont Fable in oranje.

## [0.13.5] - Opus voor nieuwe agents

- Een nieuwe agent krijgt standaard Opus, zoals Claude Code zelf. Uitbestede agents blijven op Sonnet: zij doen
  afgebakende deeltaken. Heeft je installatie al een model bewaard, dan blijft dat staan; kies Opus in Instellingen ›
  Agents › *Nieuwe agents*.

## [0.13.4] - Eenvoudiger installeren en bijwerken

- `scripts/bootstrap.sh` zet Kestrel in één keer op een nieuwe Mac: het installeert wat ontbreekt (Command Line
  Tools, Homebrew, Claude Code, gh), laat je inloggen bij GitHub en Claude, kloont de repo en draait `install.sh`.
  Opnieuw draaien werkt Kestrel bij.
- Instellingen › Updates werkt als een gewone update. Kestrel biedt alleen nog releases aan, geen commits op `main`;
  het kanaal is weg. Is er een nieuwe versie, dan zie je wat er nieuw is en één knop *Bijwerken*. Kestrel herstart
  zodra je agents klaar zijn, of meteen met *Nu herstarten*.
- Kestrel bewaart geen vorige versies meer en *Terugzetten* is weg. Bij de eerstvolgende update of installatie gaan
  ook de kopieën die eerdere versies bewaarden. Terug kan nog met een oudere tag en `scripts/install.sh` (zie de
  handleiding).
- Het 5-uurslimiet heeft geen instellingen meer in Instellingen › Agents. Het werkt zoals het standaard al deed:
  bij 80% een melding, vanaf 95% starten geen nieuwe agents, en bij het limiet wachten de agents op de reset.

## [0.13.3] - Minder dubbele instellingen

- Een repo heeft geen eigen standaardmodel meer. Elke nieuwe agent krijgt het model van Instellingen › Agents ›
  *Nieuwe agents*, ook een sessie in een bestaande worktree en *Laat Claude oplossen*.
- Een melding van een nieuw conflict komt alleen nog bij een conflict met main of tussen hoofdagents. Botst een
  hoofdagent met zijn eigen agents, dan hoort alleen die hoofdagent het; hij voegt hun werk toch samen. In
  Instellingen › Meldingen heet de schakelaar nu *Nieuw conflict met main of tussen hoofdagents*.
- Instellingen › Toezicht: *Dagelijks overzicht* en het uur staan op één regel.

## [0.13.2] - Over Kestrel en rustiger instellingen

- Kestrel is open source onder de MIT-licentie (`LICENSE`).
- *Over Kestrel* in het Kestrel-menu toont nu de commit naast de versie, wat Kestrel is, uit welke map het gebouwd is
  en welke Claude Code het gebruikt, links naar GitHub, de handleiding en de wijzigingen, de licentie, en dat Kestrel
  een onafhankelijk project is, niet van Anthropic.
- Instellingen › Agents toont alleen nog wat je kunt kiezen. Dat hulpagents zelf hun model kiezen, dat uitbesteden één
  laag diep gaat en dat elke agent in auto mode draait, staat nu als uitleg bij de sectie. *Grenzen* heet *Hoeveel
  tegelijk*.
- Standaard mogen nu 6 agents tegelijk werken in plaats van 3, zoals de spec het wilde; uitbestede agents tellen mee,
  hulpagents niet. Dat geldt voor een nieuwe installatie: wat je zelf hebt ingesteld, blijft staan.
- Instellingen › Meldingen verwijst niet meer naar de schakelaar onder Agents › Toestemming, die er sinds 0.13.1 niet
  meer is.

## [0.13.1] - Toestemming zonder schakelaars

- Instellingen › Agents toont onder *Toestemming* alleen nog *Agents starten in auto mode*, zoals in het ontwerp.
  *Veilige commando's vanzelf toestaan* en *Goedkeuren vanuit een melding* zijn geen schakelaars meer: Kestrel doet
  wat ze standaard deden. Vraagt auto mode toch om toestemming, dan gaat een veilig commando vanzelf, en de melding van
  een veilig commando heeft *Toestaan*.

## [0.13.0] - Gebruik en Toezicht zonder budget

- **Gebruik per agent.** Een nieuwe tabel *Per agent* toont per project elke hoofdagent met zijn uitbestede agents
  en hulpagents opgeteld, uitklapbaar tot op de hulpagent, met wat hij zelf gebruikte. Gemergde en opgeruimde agents
  staan onder *Eerdere agents*. *Zwaarste agents* toont elke agent apart, met zijn project en status, en
  *Per project* telt agents, wat bezig is en wat fout ging.
- **Botsing tussen hoofdagents.** Toezicht meldt het als twee hoofdagents (of hun agents) in dezelfde bestanden
  werken, zodat jij kiest wie eerst gaat. Overlap binnen één hoofdagent en zijn eigen agents is voor die hoofdagent.
- **Instellingen › Agents** volgens het ontwerp: het model per rol, het maximum aantal agents tegelijk, uitbesteden
  één laag, auto mode, en wat Kestrel doet bij het 5-uurslimiet. *Bij 80%* en *Bij 95%* kunnen uit, en bij het
  limiet kun je kiezen: wachten tot de reset, of alle agents pauzeren tot jij ze hervat.
- **Instellingen › Toezicht**: elk signaal (vastloper, botsing, context bijna vol, lang stil) kan uit.

## [0.12.0] - Projecten en het hoofdscherm

- **Het nieuwe hoofdscherm.** Links per project een boom: hoofdagent › uitbestede agent › hulpagent, elke laag
  uitklapbaar, met status, model, tijd en wat hij nu doet. Erboven *Voor jou* (J opent het volgende dat wacht), de
  filters *Alles*, *Bezig* en *Wacht op jou*, en *Klaar inklappen*. Een agent die op je wacht heeft *Beantwoorden*
  in de boom. De statusregel in de werkbalk telt wat bezig is, op je wacht of fout ging, met het 5-uurslimiet.
- **Het agentscherm.** Bovenaan het project en wie hem startte (jij, of zijn hoofdagent), de status met de tijd,
  *Onderbreken* en *Stop*, en in de review *Openen in editor* en *Commit en PR…* of *PR #n openen*. De tab *Claude*
  toont wat Claude doet zoals in de terminal: je bericht na ">", elke stap met wat hij opleverde na "⎿", rustige
  stappen (lezen, zoeken) ingeklapt, en de kaarten ertussen; *Alle events* toont de logs. Daarnaast *Wijzigingen* en
  *Terminal*. Rechts zijn agents (of *Wat er gebeurde*), de dev-server met *Openen in browser*, *Starten* en *Stop*,
  en de PR. Model en effort kies je in het invoerveld.
- **Fout**: een agent die vastloopt toont de foutmelding met *Opnieuw proberen* en *Open de terminal*.
- **De vraagkaart**: kopjes, uitleg per optie, meerkeuze, *Aanbevolen* bovenaan en altijd een eigen antwoord, ook
  in het invoerveld. Eén vraag met één keuze gaat met één klik; anders met *Antwoord sturen*, met "1 van 2
  beantwoord" erbij.
- **Project-overzicht**: *Agents en worktrees* als tabel, met uitbestede agents onder hun hoofdagent, de PR en wat
  niet gecommit is; *Repo toevoegen…* en *Nieuwe agent* bovenaan. Een niet-vertrouwde repo krijgt een balk boven het
  project en boven elke agent erin.
- **Menubalk**: wat op je wacht met het pad erbij, elke agent aan het werk (ook uitbestede agents en hulpagents),
  reviews onder *Klaar*, en *Nieuwe agent…*.
- **⌘K** toont per project hoeveel repo's, agents en wachtende dingen er zijn, bij een uitbestede agent zijn
  hoofdagent, en kan een nieuwe agent in een project starten.
- **Donker**: de accenten zijn de donkere systeemkleuren, en de terminal is in beide modi donker.
- De eerste start legt projecten, agents, uitbesteden, Toezicht en *Voor jou* uit zoals in het nieuwe ontwerp.

## [0.11.0] - Hoofdagents en uitbesteden

- Opgeruimd voor het herziene ontwerp: doelen, de orchestrator, onderdelen, budgetten, het bord, *+ Nieuw* en
  *Nieuwe sessie…* (⌥⌘N) zijn weg. De boom is per project een lijst agents, één per worktree. De keuze van de modus
  per sessie en de standaardmodus in Instellingen zijn weg.
- *Nieuw project* heeft twee stappen: naam en repo's, dan vertrouwen en worktrees.
- Het scherm met botsingen en mergevolgorde per repo is weg. De signalen per worktree (achterstand, conflicten,
  bijwerken) staan nog in de inspector; Toezicht telt per repo wat aandacht vraagt.
- Hulpagents kiezen zelf hun model en mogen zo diep als Claude wil; Kestrel vraagt niets meer bij een `Agent`-aanroep.
- De overstap van de oude app-naam is weg uit de app en de scripts.
- Nieuwe opslag voor het herziene ontwerp. Bij de eerste start na de update maakt Kestrel eerst een back-up van de
  database (in `backups/`). Repo's, projecten en instellingen blijven, net als de worktrees die er nog zijn: die
  staan in hun project als agent zonder gesprek. Doelen, onderdelen, budgetten, gesprekken, kosten, signalen en het
  gesprek met Toezicht beginnen opnieuw; de back-up heeft ze nog. *Vorige versie terugzetten* opent deze database
  niet meer: zet dan ook de back-up terug.
- *Worktrees automatisch bijwerken* hoort nu bij de repo zelf.
- **Nieuwe agent** (⌘N, of het plusje achter een project): een lege chat bovenaan het project, zonder keuzevenster.
  Geef hem een naam als je wilt; onder het veld kies je de basis (*vanaf main* of een andere branch), het model en,
  bij een project met meer repo's, de repo. Bij je eerste bericht maakt Kestrel de worktree met een branch
  `kestrel/<naam>` (uit de naam, of anders uit het bericht; bestaat die al, dan `-2`, `-3`, …), een vrije poort, draait
  het setup-script en start dan de agent in auto mode. *Weggooien* haalt een lege agent weg; er is dan nog niets
  gemaakt.
- **Auto mode** voor elke agent: Claude Code beoordeelt zelf wat veilig is en vraagt minder. Vragen van Claude en
  plannen komen nog als kaart; na je akkoord op een plan gaat Claude verder in auto mode (de keuze *Daarna:* en de
  knop *Edits automatisch* zijn weg). Houdt auto mode iets tegen, dan zie je dat in het gesprek en in Logs, en Claude
  gaat verder zonder. Gebeurt het 3 keer op rij, dan vraagt Claude het je, met de reden erbij.
- **Uitbesteden**: een agent kan delen van zijn werk uitbesteden aan nieuwe agents, elk met een eigen worktree,
  branch (`<zijn branch>-<naam>`) en poort, afgesplitst van zijn laatste commit. Met niet-gecommit werk weigert dat,
  met de reden erbij. Uitbestede agents staan in de boom onder hun hoofdagent, tellen mee in *Agents tegelijk* (anders
  wachten ze in de wachtrij), besteden zelf niets uit en maken geen PR. De hoofdagent volgt ze, stuurt ze berichten,
  stopt ze, en meldt ze klaar nadat hij hun branch in de zijne heeft samengevoegd; Kestrel ruimt dan hun worktree en
  branch op. Het standaardmodel staat in Instellingen › Agents (*Uitbestede agents*, Sonnet).
- Een hoofdagent hoort het vanzelf als er iets gebeurt: een beurt van een van zijn agents is klaar, een agent staat
  op *Fout*, er botst iets met zijn branch of die van zijn agents, main heeft nieuwe commits in bestanden waar zij aan
  werken, de CI van zijn PR is rood, of zijn PR is gemerged. Wat binnen 10 seconden gebeurt, komt in één bericht;
  tijdens het limiet wacht het, en na een herstart van Kestrel gaat het alsnog. Een vraag van een agent aan jou
  blijft bij jou.
- Is de PR van een hoofdagent gemerged, dan ruimt Kestrel ook de worktrees en branches op van zijn agents die in die
  PR zitten en geen niet-gecommit werk hebben. Een agent die niet is samengevoegd of nog werk heeft, blijft staan;
  de melding van de merge zegt welke en waarom. Weigert Kestrel een agent op te ruimen als de hoofdagent hem klaar
  meldt, dan zie je de reden in het gesprek van allebei.
- **Code opruimen**: *Commit en PR…* van een hoofdagent begint met `/simplify` en `/code-review` over zijn hele
  branch, ook het werk van zijn agents, en laat hem oplossen wat eruit komt; daarna pas de commit. Het vinkje staat
  standaard aan. In de Review staat een knop *Code opruimen*, en bij *Controles* wat elke stap opleverde (klik voor
  het hele antwoord). *Commit en PR…* toont ook welke agents al zijn samengevoegd, en waarschuwt als er nog een loopt
  of niet is samengevoegd: dat werk komt niet in de PR.
- *Veilige commando's vanzelf toestaan* noemt *Handmatig* niet meer: die modus is er niet meer.
- **Effort per agent**: in hetzelfde menu als het model (*Sonnet · high*), bij een nieuwe agent en in de chat.
  *Standaard* laat Claude Code kiezen; low tot en met max kies je zelf. Wisselen kan tijdens het werk, zonder
  herstart, en de keuze blijft na een herstart van Kestrel. Een uitbestede agent krijgt de effort van zijn
  hoofdagent, tenzij die een andere kiest.

## [0.10.1] - Ophalen van GitHub

- *Ophalen van GitHub…* (in het project-overzicht bij Worktrees, en met ⌘K): de open pull requests van een repo
  en de branches op origin die hier nog geen worktree hebben, met een vinkje per stuk en het onderdeel waar ze
  heen gaan. Zo ga je in Kestrel verder met werk van een andere Mac of een gepushte branch. Kestrel maakt er een
  worktree van (met het setup-script); een pull request blijft eraan gekoppeld, zodat CI, mergen en opruimen na de
  merge werken zoals bij een PR die Kestrel zelf maakte. Branches die al in `main` zitten of waarvan de PR al
  gemerged is, staan er niet bij; een PR uit een fork kan nog niet.
- Heeft een worktree al een open pull request, dan doet *Commit en push* alleen dat: de nieuwe commits komen in die
  PR, zonder titel en tekst opnieuw in te vullen. Een PR naar een andere branch dan `main` vergelijkt Kestrel met
  die branch.
- Een gesprek met Claude gaat niet mee naar een andere Mac: Claude Code bewaart het op de Mac waar de sessie liep.
  In een opgehaalde worktree start je een nieuwe sessie.

## [0.10.0] - Menubalk, zoeken en eerste start

- Kestrel staat in de menubalk, met een valk en het aantal dat op je wacht. Het paneel toont het 5-uurslimiet, wat
  op je wacht (een veilig commando sta je daar meteen toe) en wat bezig is per doel of feature, met het aantal
  agents en de kosten. Vanuit het paneel open je Kestrel, start je een doel of feature en pauzeer je alle agents
  in één keer; *Alles hervatten* laat ze weer verder gaan. Een nieuwe versie van Kestrel zie je er ook.
- Sluit je het venster, dan blijft Kestrel in de menubalk en werken de agents door (uit te zetten in Instellingen ›
  Algemeen). Stop je Kestrel terwijl agents werken, dan vraagt hij het eerst; ze gaan bij de volgende start verder.
- ⌘K zoekt in projecten, onderdelen, doelen, features, branches en pull requests (ook `#57` of een deel van een
  branchnaam), met acties: een nieuw doel in het onderdeel, het onderdeel bijwerken vanaf main, Toezicht vragen
  wat een doel kost. ↩ opent in de boom, ⌘↩ op het bord. Leeg toont het wat wacht en wat loopt.
- Welkomstscherm bij de eerste start en na een update van Claude Code: Claude Code, de login, `git` en `gh` (met
  GitHub), een testsessie op Haiku en je eerste project. Het staat ook in het menu Sessie.
- Instellingen heeft zes tabbladen: Algemeen, Agents, Toezicht, Projecten, Meldingen en Updates.
  - Algemeen: boom of bord bij openen, je editor, wat er gebeurt bij afsluiten en in de menubalk blijven.
  - Agents: het standaardmodel per rol (orchestrator, hoofdagent van een feature en hulpagents),
    *Altijd aan jou vragen* als een hulpagent zwaarder wil, agents tegelijk, en de toestemmingen. Een nieuwe repo
    krijgt het model van de hoofdagent, standaard Sonnet (was Opus); per repo pas je het aan.
  - Projecten: je projecten met hun repo's en of je ze vertrouwt.
  - Meldingen: per soort aan of uit, en het geluid.
- Veilige commando's (`ls`, `cat`, `git status`, tests en lint) staat Kestrel nu vanzelf toe, behalve in
  *Handmatig* en *Alleen plannen*. Uit te zetten in Instellingen › Agents.
- Claude Code bijwerken in Instellingen › Updates: Kestrel vraagt Homebrew of er een nieuwe versie is en draait
  `brew upgrade` als je op *Bijwerken* klikt. Lopende sessies houden hun versie.
- `scripts/release.sh` maakt een release: versie, CHANGELOG-sectie, tag en push.

## [0.9.0] - Toezicht en budget

- De app heet nu Kestrel. Bij de eerste start verhuist hij je gegevens, cache en instellingen van de oude naam en
  staat hij als `Kestrel.app` in Programma's. Het oude icoon in het Dock kun je weghalen. macOS vraagt opnieuw of
  Kestrel meldingen mag sturen, want het is voor macOS een nieuwe app.
- Kosten in geschatte dollars: wat het werk via de API gekost zou hebben, uit Claude Code. Per beurt, per agent
  (ook elke hulpagent) en per model, opgeteld per feature, doel, onderdeel en project. Je ziet ze in de boom, bij
  een sessie, bij een doel en in Gebruik. Met een abonnement betaal je dit niet per beurt; het laat zien wat zwaar
  en licht werk is.
- Budget: een doel krijgt $25, een eigen feature $10. Andere bedragen stel je in bij Instellingen › Toezicht, per
  onderdeel in *Onderdeel bewerken*, en per doel of feature als het zover is.
- De orchestrator kiest per feature een model en een budget en zegt waarom (*Waarom deze modellen*). Hij kan je in
  de plankaart één vraag stellen met keuzes, een feature splitsen (1 → 1a en 1b) en om meer budget vragen: dan
  kies je *Budget naar …* of *Afronden binnen …*.
- Toezicht let op alles: een agent die steeds dezelfde fout maakt zonder iets te veranderen (4×), een budget op 80%
  en 100%, twee doelen in dezelfde paden, een context die bijna vol is en een agent die lang stil is. Bij een
  vastloper of een op budget pauzeert hij de agent; hij stopt nooit iets. Verder gaan kan met *Hervatten*, *Verder
  met een hint…* of *Fris beginnen* (een nieuwe sessie met dezelfde opdracht; de wijzigingen blijven staan).
  Pauzeren kan ook zelf, per doel.
- Toezicht heeft een eigen weergave (⌘1) met de signalen, het budget per doel en een gesprek: vraag waar het staat
  of wat het meest kost. Een kleine Claude-sessie zonder tools legt signalen uit en schrijft om 17:00 een
  dagrapport.
- Wil een hulpagent naar een zwaarder model terwijl het budget hoog staat, dan vraagt Kestrel het jou (*Ander
  model*).
- Is een doel klaar, dan stelt de orchestrator een volgorde voor om te mergen, met een notitie per feature.
  *Mergen in deze volgorde* doet het voor je (squash of merge-commit) en ruimt daarna de worktrees op; of je merget
  zelf op GitHub en Kestrel ruimt op als hij het ziet.
- Gebruik (⌘2): kosten of tokens per dag per model, per project en onderdeel, de zwaarste agents, het 5-uurs- en
  weeklimiet en wat Kestrel bij het limiet doet. Export als CSV. Bij 80% van het 5-uurslimiet krijg je een melding;
  vanaf 95% start Kestrel geen nieuwe agents. De statusregel toont het 5-uurslimiet.
- Instellingen › Toezicht: model, wanneer Toezicht kijkt, of hij mag pauzeren, de drempels, het dagrapport, de
  budgetten en de limieten.
- Bedragen van vóór deze versie komen uit de oude telling. Daar telde de eerste beurt na een herstart van de app
  de hele sessie nog eens, dus oudere dagen in Gebruik kunnen te hoog zijn.
- De database krijgt een migratie die alleen toevoegt. Eerdere versies in `previous/` gaan bij de overstap naar de
  prullenbak, want die gebruiken de oude datamap: *Vorige versie terugzetten* kan weer na de volgende update.

## [0.8.0] - De agentboom

- In de boom staan onder elke feature en deeltaak nu de hulpagents die Claude start, tot drie lagen diep, en de
  commando's die op de achtergrond lopen. Je ziet per hulpagent het model, de status en wat hij nu doet. Van wat al
  klaar is, blijven de vijf laatste staan; de rest wordt één regel. ← gaat naar de agent die hem startte.
- Kies je een hulpagent, dan zie je zijn opdracht, zijn verslag aan wie hem startte en zijn uitvoer, live zolang hij
  loopt. *Stop deze subagent* stopt alleen hem (en wat hij zelf startte); de hoofdagent en de rest gaan door. Een
  bericht over een hulpagent gaat naar de hoofdagent, met erbij over wie het gaat.
- Na een herstart staat de boom er nog, met wat elke hulpagent deed en rapporteerde.
- Instellingen › Agents: het model van hulpagents (standaard Haiku) en *Hulpagents diep* (standaard 2: een
  hulpagent mag nog één laag starten). Een diepere aanroep weigert Kestrel, met een reden die Claude leest. Kiest
  de agent zelf een model voor een hulpagent, dan geldt dat.
- Een approvalkaart zegt welke hulpagent iets vraagt. Logs heeft het filter *Hulpagents*.
- De database krijgt een migratie die alleen toevoegt. Zet je *Vorige versie terug* naar `v0.7.0`, dan blijft alles
  werken, zonder de boom.

## [0.7.0] - Projecten en het nieuwe hoofdscherm

- Je werkt nu per project: één klant of product, met een kleur en één of meer repo's. Een project heeft onderdelen,
  zoals Users of Ritten, met paden en notities voor agents, en altijd *Meerdere onderdelen*. Bij de update wordt elke
  gekoppelde repo een project met alleen *Meerdere onderdelen*; je doelen en worktrees horen daar dan bij.
- Het hoofdscherm is nieuw. Links Toezicht, *Voor jou* met een teller, en de projecten met hun onderdelen en hoeveel
  er bezig is. In het midden de boom: per onderdeel de doelen met hun deeltaken en je eigen features, met status,
  model en wat de agent nu doet (↑↓ kiezen, ←→ in- en uitklappen, J naar de volgende die op je wacht). Of het bord,
  met de features per status: Gepland, Bezig, Wacht op jou, Review, PR en klaar. Rechts een focusvenster dat past bij
  wat je kiest: het plan en de deeltaken van een doel, of het gesprek, de diff en de terminal van een agent.
- *Voor jou* zet alles wat op je wacht uit alle projecten op een rij, oudste eerst: approvals, vragen, plannen, het
  plan of een bericht van een doel, features die klaar zijn voor review en agents die met een fout stopten. Eén staat
  groot, met het gesprek of de diff erbij; ⌘↩ staat toe. Is het afgehandeld, dan komt de volgende.
- *+ Nieuw* (⌘N) vraagt waar (project en onderdeel) en wat: een doel met een orchestrator, een eigen feature met een
  model naar keuze, of een taak bij een doel dat daar loopt. *Nieuwe sessie…* zit nu onder ⌥⌘N.
- Meer doelen tegelijk, ook in één repo: elk doel heeft een eigen orchestrator. Ze delen één map per repo, want ze
  schrijven niet.
- De notities van een onderdeel gaan mee naar de orchestrator en naar elke sessie in een worktree van dat onderdeel.
  Bij *Meerdere onderdelen* krijgt het de notities van elk onderdeel, met zijn paden. Gewijzigde notities gelden voor
  sessies die daarna starten.
- *Nieuw project* gaat in drie stappen: naam, kleur en repo's (map kiezen, klonen of een pad typen); onderdelen,
  voorgesteld uit de mappen; vertrouwen, map voor worktrees en setup-script. Een repo die al gekoppeld is, gaat naar
  het nieuwe project; zijn oude project verdwijnt als er niets van jou in overblijft.
- *Onderdeel bewerken*: naam, paden, notities en het model van de orchestrator. Verwijder je een onderdeel, dan gaan
  zijn doelen en features naar *Meerdere onderdelen*.
- Het *Project-overzicht* toont de repo's met hun vertrouwen, alle worktrees, de onderdelen en de afgeronde doelen.
  *Opruimen* gooit gemergde, schone worktrees in één keer weg. Een worktree met wijzigingen die niet gecommit zijn
  blijft staan tot jij kiest: bekijken, een stash maken en opruimen, of na bevestiging toch weggooien.
- Nieuwe kleuren en een nieuw icoon, alvast uit het ontwerp van Kestrel. Bezig is groen, wacht op jou oranje,
  review paars, fout rood en PR blauw, in tinten die op wit beter leesbaar zijn, en met een eigen tint in donkere
  modus. Het icoon is de kop van een torenvalk; in kleine formaten een eenvoudiger versie.
- De database krijgt een migratie die alleen toevoegt. Zet je *Vorige versie terug* naar `v0.6.1`, dan blijft alles
  werken, zonder projecten en onderdelen; laat dan per repo hooguit één doel lopen, want die versie volgt er één.

## [0.6.1] - Afbeeldingen in een opdracht

- Je kunt een afbeelding in een opdracht zetten, zoals in de terminal van Claude Code: plak een screenshot met ⌘V
  of sleep een afbeelding in het veld. Hij staat er als miniatuur met een ✕ om hem weg te halen, en Claude krijgt
  hem mee met je tekst. Dat kan bij een nieuwe sessie, de opdracht in een worktree, een vervolgopdracht, en het doel
  en de planfeedback van de orchestrator.
- PNG, JPEG, GIF en WebP gaan zoals ze zijn tot 2000 pixels en 5 MB. Andere formaten (zoals TIFF van het klembord
  of HEIC van een iPhone) en grotere afbeeldingen maakt Kestrel eerst kleiner. Hooguit 10 afbeeldingen per
  bericht en 30 MB per bestand; wat niet kan, meldt het veld.
- Sleep je een ander bestand in het veld, zoals een video of een PDF, dan komt het pad tussen aanhalingstekens in
  de tekst en leest Claude het bestand zelf. Een video kan Claude niet bekijken. Links typ of plak je gewoon als
  tekst.
- Het gesprek toont je afbeeldingen bij je bericht, ook na een herstart. Klik op een miniatuur voor de grote
  versie.
- Een bericht met afbeeldingen in de wachtrij houdt ze, ook als de sessie eerst moet hervatten of de app opnieuw
  start.
- Feedback op een plan in een sessie gaat zonder afbeeldingen; stuur ze daarna als vervolgbericht. Bij een doel van
  de orchestrator ziet alleen de orchestrator de afbeeldingen; wat een deeltaak ervan moet weten, zet hij in de
  opdracht.
- Het veld voor een vervolgopdracht is een nieuw tekstveld: ↩ verstuurt nog steeds, ⌥↩ of ⇧↩ geeft een nieuwe
  regel. De velden voor een opdracht maken van je aanhalingstekens en streepjes geen gekrulde of lange meer, en
  verbeteren geen woorden: wat je typt, gaat zo naar Claude.
- De database krijgt een migratie die alleen toevoegt (een tabel voor afbeeldingen in de wachtrij). Zet je *Vorige
  versie terug* naar `v0.6.0`, dan blijft alles werken; afbeeldingen die dan nog in de wachtrij staan, gaan niet
  mee.

## [0.6.0] - Orchestrator

- Het conflictoverzicht heet nu *Orchestrator*, ook in het Engels. Wat het liet zien (overlap, conflicten,
  achterstand, *Alles bijwerken*) staat er nog, en de instellingen van de repo houden hun waarden.
- De orchestrator kan een doel krijgen. Een Claude-sessie leest de repo en legt een plan met deeltaken voor als
  plankaart: *Akkoord*, *Aanpassen…* (met wat er anders moet) of *Afwijzen*. Model standaard Sonnet, in te
  stellen per repo bij de orchestrator. Per repo één doel tegelijk.
- Na je akkoord start hij per deeltaak een worktree (met het setup-script) en een sessie, binnen het maximum aantal
  sessies tegelijk. Hij volgt ze: als een beurt klaar is, een sessie op *Fout* staat, er een nieuw conflict is, de
  CI rood wordt of een PR gemerged is, krijgt hij één gebundeld bericht. Dan kiest hij een vervolgopdracht,
  bijwerken met main, de volgende deeltaak of afronden.
- Heeft hij de diff van een deeltaak nagekeken, dan maakt Kestrel de PR zoals bij *Commit & PR*: de sessie stelt
  de teksten voor, dan commit, push en `gh pr create`. Jij reviewt en merget.
- Hij schrijft zelf geen code, merget niet, keurt geen approvals goed en ruimt niets op. Vragen en approvals van de
  sessies komen bij jou, zoals altijd. Wil hij een sessie die jij startte iets sturen, dan wordt dat een kaart:
  *Doorsturen* of *Niet sturen*.
- Bij de orchestrator zie je het doel, de deeltaken met status, worktree en logboek (wat hij deed en waarom), en
  hoeveel tokens en context hij gebruikt. *Gesprek openen* toont zijn gesprek; daar kun je hem ook zelf iets
  vragen. *Doel stoppen…* stopt hem; de sessies van zijn deeltaken blijven als gewone sessies.
- Meldingen als het plan op je akkoord wacht, als een kaart op je wacht en als het doel klaar is.
- De orchestrator werkt in een eigen map `_orchestrator` in de worktreemap van de repo: de base branch zonder eigen
  branch, bijgewerkt na elke fetch. Je ziet die map niet tussen de worktrees.
- De database krijgt een migratie die alleen toevoegt. Zet je *Vorige versie terug* naar `v0.5.3`, dan blijft alles
  werken; daar staat `_orchestrator` dan wel als gewone worktree in de lijst, en heet het scherm weer
  Conflictoverzicht.

## [0.5.3] - Repo-overzicht in een smal venster

- Het repo-overzicht past ook in een smal venster. Bij ongeveer 980 punten breed met lange paden of
  branchnamen viel de reponaam links weg, werd de sidebar smaller geduwd en liep het paneel rechts buiten het
  venster. Nu staan *Instellingen* en *Wat de repo meebrengt* onder het overzicht zodra het repo-overzicht
  smaller is dan 1000 punten, gaat *Repo-instellingen* onder de naam als die er niet naast past, en staat elke
  worktree als eigen regel (status en poort onder de branch, een lange branchnaam in het midden ingekort) als de
  tabel anders te breed wordt. Houd je de muis op een ingekorte naam, branch of map, dan zie je hem helemaal.

## [0.5.2] - Conflictoverzicht in een smal venster

- Het conflictoverzicht past ook in een smal venster. Bij ongeveer 980 punten breed viel de titel links weg en liep
  het paneel rechts buiten het venster. Nu staan *Bijwerken* en *Hoe het werkt* onder het overzicht zodra het
  conflictoverzicht smaller is dan 1000 punten, gaan de knoppen per worktree onder de rij als de tabel anders te
  breed wordt, en staat in een nog smaller venster elke worktree als eigen blok.
- In de tabel van het conflictoverzicht wordt een branchnaam niet meer ingekort zolang er ruimte is. Een lange lijst
  bestanden bij *Botst of raakt* en een lang pad bij *Dezelfde bestanden* lopen door op de volgende regel in
  plaats van het scherm breder te maken.

## [0.5.1] - Conflictoverzicht zonder nummers

- De nummerafspraak en de genummerde lijsten zijn weg. De afspraak ging standaard mee met elke sessie in elke
  repo, terwijl hij maar één probleem in één repo oploste. Afspraken voor sessies zet je in de `CLAUDE.md` van de
  repo; Kestrel voegt zelf niets meer toe aan de systeemprompt.
- Sessies die al liepen, houden de afspraak in hun systeemprompt tot hun gesprek gecompacteerd wordt; nieuwe
  sessies starten zonder.
- Het conflictoverzicht toont geen dubbele nummers meer, en de badge in de sidebar telt alleen worktrees met een
  conflict. Wat je in `v0.5.0` instelde, blijft ongebruikt in de database staan, zodat terugzetten naar `v0.5.0`
  werkt.

## [0.5.0] - Conflictoverzicht en bijwerken

- *Conflictoverzicht* per repo (in de sidebar onder de repo): welke worktrees dezelfde bestanden wijzigen, welke met
  main of met elkaar zouden botsen (met de bestanden), hoe ver elke worktree achterloopt, de mergevolgorde van open
  PR's en dubbele nummers. Alles via git, zonder tokens; niet-gecommit werk telt mee en geen worktree verandert. Het
  conflictoverzicht kijkt na elke beurt en commit, na een merge en elke 5 minuten na `git fetch`, en geeft één
  melding per nieuw conflict. De sidebar toont per worktree *botst* of hoeveel commits hij achterloopt.
- *Bijwerken met main* per worktree en *Alles bijwerken*: Kestrel doet `git merge` zonder lopende beurt en
  zonder niet-gecommitte wijzigingen, en zet een regel in het gesprek. Bij een voorspeld conflict *Laat Claude
  oplossen*, bij niet-gecommit werk *Laat Claude bijwerken*: het bericht gaat naar de sessie van de worktree, of
  naar een nieuwe sessie. *Automatisch bijwerken* is een instelling per repo en staat standaard uit.
- Nummerafspraak per repo (repo-instellingen): elke nieuwe sessie krijgt hem mee; standaard worden nieuwe bugs een
  GitHub-issue en krijgen punten in plannen pas op main een nummer. Met *genummerde lijsten* (een bestand zoals
  `docs/BUGS.md` of een map met één bestand per punt) meldt het conflictoverzicht een nummer dat twee branches, of
  een branch en main, voor iets anders gebruiken.
- De inspector van een sessie of worktree toont het conflictoverzicht: achterstand, wat botst en de knoppen.

- Kestrel is er nu ook in het Engels. Kies in Instellingen › Algemeen › Weergave *Systeem* (de taal van
  macOS), *Nederlands* of *English*; de nieuwe taal geldt na een herstart, met de knop *Nu herstarten*. De taal
  per app in Systeeminstellingen › Algemeen › Taal en regio werkt ook.
- Berichten die Kestrel naar Claude stuurt (verder na een herstart, opmerkingen uit de review, *Delen met
  Claude*, *Fout naar Claude sturen*) en de commit- en PR-tekst die Claude voorstelt, volgen de taal van de app.
- Opgelost: een sessie waarin Claude een agent op de achtergrond liet werken, ging al naar *Review* of
  *Gereed* terwijl die agent nog bezig was. Nu blijft de sessie *Bezig* (en houdt hij zijn plek in de wachtrij)
  tot Claude het antwoord van de agent heeft verwerkt. Het gesprek toont hoeveel agents er op de achtergrond
  werken. Het proces wordt in die tijd niet meer gestopt omdat er geen activiteit was. Een beurt die Claude
  daarna zelf begint, telt mee als gewone beurt.

## [0.4.0] - Review en pull requests

- Tabblad *Diff* bij een sessie: alle wijzigingen van de worktree tegen de base branch (ook wat Claude al
  committe en nieuwe bestanden), per bestand met +/−. Vink bestanden af als *Bekeken*; verandert een bestand
  daarna, dan vervalt het vinkje. *Witruimte negeren* verbergt wijzigingen in alleen spaties.
- Opmerkingen per regel (plusje of dubbelklik): bewerken, verwijderen en apart of allemaal tegelijk naar Claude
  sturen in dezelfde sessie. Rechts de laatste samenvatting van Claude en de controles die Claude draaide
  (tests, builds, linters), met de volledige uitvoer en *Opnieuw draaien*.
- *Commit & PR maken*: Claude stelt commit-bericht, titel en beschrijving voor; kies de base branch, reviewers,
  labels en concept. Daarna commit → push → `gh pr create` met voortgang per stap.
- De inspector en de sidebar tonen de PR en de CI-status (elke minuut bijgewerkt). Wordt de CI rood, dan krijg
  je een melding en stuur je de fout met één klik naar Claude.
- Na de merge archiveert Kestrel de sessies en ruimt het de worktree en lokale branch op (beide in te
  stellen per PR). Met niet-gecommitte wijzigingen blijft de worktree staan. Een sessie waarvan de worktree is
  opgeruimd blijft leesbaar, maar kan niet meer verder.
- Tabblad *Terminal*: terminals in de worktree met `PORT`, `WORKTREE` en `REPO_ROOT`, een dev-server-tab
  (commando per repo in de repo-instellingen) met herstarten en stoppen, de commando's van Claude met hun
  uitvoer, *Laatste 50 regels naar Claude sturen* en *Open in Terminal.app*.
- In een smal venster klappen de zijpanelen van *Diff* en *Terminal* in; de knop met het paneel-icoon haalt ze
  terug.
- Status, diff en review-status werken live bij als er iets in de worktree verandert (FSEvents).
- Opgelost: *Repo koppelen* liep vast als je de map veranderde nadat er al een repo was gevonden.

## [0.3.1] - Updates vanuit de app

- Instellingen › Updates: geïnstalleerde versie en bronmap, kanaal *Releases* (tags) of *Nieuwste* (`main`),
  controleren bij opstarten en daarna elke 6 uur (`git fetch --tags` in de bron) of met *Nu controleren*.
- Is er een nieuwere versie, dan zie je de wijzigingen uit `CHANGELOG.md`, krijg je één melding en staat er een
  regel onder de sidebar.
- *Bouwen en bijwerken* bouwt de nieuwe versie naast de huidige, in een eigen kloon van de bron; je checkout en
  branches blijven onaangeroerd. Mislukt het bouwen, dan verandert er niets en zie je het bouwlog.
- Wisselen zodra alle agents klaar zijn, of meteen: sessies stoppen netjes en gaan na de herstart verder. Vóór
  het wisselen maakt Kestrel een back-up van de database.
- De vorige versie blijft bewaard (de laatste drie); *Terugzetten…* zet hem terug en laat je data staan.
- `scripts/bundle.sh` legt de bronmap vast in de app (`KestrelSource`); `KESTREL_SOURCE` en
  `KESTREL_BUNDLE_ID` sturen dat.

## [0.3.0] - Approvals en meldingen

- Goedkeuren in de app: vraagt Claude toestemming, dan staat er een kaart onder het gesprek met het commando of
  de wijziging. *Eenmalig toestaan* (⌘↩), *Altijd toestaan in deze repo*, *Edits automatisch* of *Weigeren…*
  met een reden die Claude leest. De sessie staat dan op *Wacht op jou*.
- *Altijd toestaan in deze repo* bewaart de regel bij de repo; nieuwe sessies krijgen hem mee en open vragen
  die eronder vallen, worden meteen beantwoord.
- Vragen van Claude als kaart: opties, meerkeuze en een eigen antwoord. Beantwoorde vragen blijven in het
  gesprek zichtbaar.
- Plannen ter goedkeuring: *Akkoord* met de modus voor daarna, *Aanpassen…* met feedback (ook via het
  berichtveld) of *Afwijzen*. Het plan van een sessie die alleen mag plannen, bouwt na akkoord een nieuwe
  sessie in een eigen worktree; de plansessie wordt gearchiveerd.
- macOS-meldingen als een sessie op je wacht, klaar is voor review, met een fout stopt of je limiet bereikt.
  Veilige commando's keur je goed vanuit de melding (*Toestaan*) zonder de app te openen; verwijderen,
  pushen, installeren, netwerk en alles wat Kestrel niet kan controleren, keur je goed in de app.
- Wat op je wacht: aantal op het Dock-icoon, een bel in de werkbalk en een telling onder de sidebar.
- Instellingen: meldingen aan of uit.
- Vragen die openstaan als een beurt onderbroken wordt of het proces stopt, vervallen.
- Kestrel heeft een eigen app-icoon: drie sporen uit één, met een gekleurde wagon per sessie.
- Opgelost: het venster werd leeg bij een sessie die alleen mag plannen.

## [0.2.0] - Sessies

- Claude Code koppelen: Kestrel zoekt de `claude`-CLI, toont versie en login, opent Terminal om in te loggen
  en doet een korte testsessie met Haiku. Ook bereikbaar via Instellingen › Claude Code.
- Sessies starten vanuit *Nieuwe sessie* (⌘N) of vanuit een worktree: opdracht, repo, nieuwe of bestaande
  worktree (branchnaam voorgesteld uit de opdracht), model, toestemmingen en *eerst een plan maken*.
- Gesprek per sessie: berichten, tool-calls ingeklapt met invoer en resultaat, denkblokken inklapbaar,
  vervolgberichten (ook tijdens een beurt; ze gaan mee na de beurt), model en modus wisselen.
- *Pauzeer* onderbreekt de beurt (het proces blijft); *Stop* stopt het proces met SIGINT. Een volgend bericht
  hervat de sessie met `--resume`. Een proces dat 15 minuten niets doet, stopt vanzelf.
- App afsluiten stopt alle sessies netjes; bij het openen gaan ze verder. Een beurt die halverwege werd
  onderbroken, loopt dan door.
- Wachtrij met maximaal 3 sessies tegelijk (instelbaar); bij een abonnementslimiet pauzeert de wachtrij tot de
  limiet vrijkomt. Eén schrijvende sessie per worktree; een tweede mag alleen plannen.
- Statussen *In wachtrij*, *Bezig*, *Review*, *Gereed*, *Fout* en *Klaar* in de sidebar en de kop van de sessie.
- Inspector met worktree, context, tokens per sessie en de limieten van je abonnement.
- Logs-tab met alle events van de sessie, filters, zoeken, de JSON van het gekozen event en het transcript in
  Finder of als export.
- Mac wakker houden zolang een sessie bezig is (instelbaar).
- Instellingen: aantal sessies tegelijk, standaardtoestemmingen en Mac wakker houden.
- Nog geen goedkeuren in de app (fase 3): kies *Edits automatisch* of *Auto*; wat toestemming nodig heeft,
  wordt geweigerd.

## [0.1.0] - Fundament

- Repo koppelen vanuit een lokale map of door te klonen van GitHub (`gh`), met per repo een worktree-map,
  setup-script, poortbereik en standaardmodel.
- Vertrouwensstap: Kestrel toont wat de repo meebrengt (CLAUDE.md, hooks, omgevingsvariabelen,
  hulpcommando's, MCP-servers, plugins, agents, skills) en bewaart een vingerafdruk. Wijkt een nieuwe worktree
  daarvan af, dan vraagt de app opnieuw. Vertrouwen kun je later intrekken of opnieuw geven.
- Worktrees aanmaken vanaf `origin/<standaardbranch>` (of een bestaande branch), met een vrije poort en het
  setup-script met live log.
- Repo-overzicht met de hoofd-checkout en worktrees, status, poort en *Opruimen* voor gemergde, schone
  worktrees. Worktree verwijderen weigert bij niet-gecommitte wijzigingen; een niet-gemergde branch blijft staan.
- Instellingen: thema (Systeem, Licht, Donker) en de standaardmap voor worktrees.
- Opslag in SQLite met migraties en een back-up vóór elke migratie.
- `scripts/install.sh` en `scripts/dev.sh`.
- Spec, design, plan, CLI-notities en afspraken voor Claude Code.
