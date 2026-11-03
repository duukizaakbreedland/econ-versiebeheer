---
name: econ-export-sync
description: Controleer de eCon-versiebeheer-tool (Supabase) tegen een eCon-export per omgeving (TST/ACC/PRD) en rapporteer de verschillen. Sinds 15-10-2026 wordt de tool handmatig bijgehouden en is een export alleen nog een check; doorvoeren alleen per verschil na akkoord. Gebruik zodra iemand modelexports (zips) en/of Generic Model-Excels aanlevert, of vraagt om "de tool te checken tegen eCon", "klopt de tool nog met eCon", "de exports te vergelijken".
---

# De versiebeheer-tool controleren tegen een eCon-export

**Sinds 15 oktober 2026 is de tool leidend.** Het team houdt versies, koppelingen en
releases handmatig bij; een export is alleen nog een controle. Dat betekent:

- Standaard **alleen vergelijken en rapporteren** (stap 1–4). Geen SQL draaien.
- Leg de verschillen voor als lijst: per verschil wat de tool zegt en wat eCon zegt.
  Een verschil kan betekenen dat de tool achterloopt, maar ook dat eCon nog moet worden
  aangepast; dat beslist de gebruiker.
- Pas na akkoord, en alleen voor de verschillen die de gebruiker aanwijst, iets doorvoeren
  (stap 5–7). Haal uit `sync.sql` alleen de regels die bij die verschillen horen; draai nooit
  de hele `sync.sql`, want die zet ook handmatige wijzigingen terug.

Hieronder de volledige werkwijze, zoals die gold toen exports nog de waarheid waren. Voor een
check zijn alleen de stappen tot en met 4 nodig.

Al het werk loopt via `tools/sync_export.py` en de Supabase CLI. Gebruik niet de
Supabase MCP voor het schrijven: de SQL is tientallen kB en gaat dan volledig door de
context.

## Invoer

**Standaard: een batchmap uit econ-modellen** (`../../econ-modellen/<klant>/batches/<datum>/`,
naast deze repo). Nieuwe exports gaan eerst daarheen: zips in `econ-modellen/_inbox/`, dan
vanuit de e-Con Kennisbank `node scripts/econ-model/inlezen.js ../econ-modellen/_inbox --klant <klant> --datum <jjjj-mm-dd>`
(zie `econ-modellen/README.md`). Die map bevat per omgeving de zip en een `omgevingen.json`
met de hoofdmodellen; een Generic Model-Excel mag erbij, maar is niet nodig: zonder Excel
neemt het script de hoofdmodellen uit `omgevingen.json` (daar afgeleid uit de export: nergens
als submodel aangeroepen, nieuwste versie). Het rapport zegt per omgeving waar de hoofdmodellen
vandaan komen. Let op: afgeleid tellen losse test- en demomodellen ook als hoofdmodel; die
verschijnen dan als registratie of nieuwe keten in TST. Noem ze apart, niet als verschil.
Een model dat in een omgeving niet draait (de gebruiker beslist), komt in
`econ-modellen/<klant>/geen-hoofdmodel.json`; daarna in de kennisbank
`node scripts/econ-model/inlezen.js --bijwerken --klant <klant>` en de controle opnieuw.

Een losse map kan nog steeds, met per omgeving een zip (bijv. `Export PRD 2.zip`) en een
Generic Model-Excel (kolommen: naam | interface | actieve versie | omschrijving); de omgeving
staat in de bestandsnaam (`PRD`/`PROD`, `ACC`, `TST`).

Vanuit elk hoofdmodel loopt het script de boom af via de `REFERENCES` in de XML. Ontbreekt
er een bestand, stop dan en vraag erom; het script weigert ook.

## Stappen

1. **Klaarzetten.** Lees de exports in econ-modellen in (zie *Invoer*) en gebruik die batchmap.
   Geen eigen kopie meer onder `export/`; staat er toch klantdata in deze repo, dan alleen in
   `export/`, dat in `.gitignore` staat en zo moet blijven: de repo is openbaar.

2. **CLI-check.** `npx supabase migration list --linked` moet werken. Geeft dat een fout over
   een access token of een niet-gekoppeld project, dan moet de gebruiker zelf
   `npx supabase login` en `npx supabase link --project-ref nuayzeiewrrmhuqqumfb` draaien.

3. **Back-up.** Het gratis plan heeft geen back-up die je terug kunt zetten, dus maak er zelf een:
   ```bash
   B=export/backup/<jjjj-mm-dd>; mkdir -p $B; for t in organizations environments models model_versions environment_versions dependencies chains work_items deployment_logs deployment_log_versions deployment_log_dependencies activity_log; do npx supabase db query --linked "select * from $t" 2>/dev/null | node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const r=JSON.parse(s).rows;require('fs').writeFileSync(process.argv[1],JSON.stringify(r,null,1));console.log(process.argv[1], r.length)})" "$B/$t.json"; done
   ```

4. **Verschil bepalen.**
   ```bash
   python tools/sync_export.py ../../econ-modellen/<klant>/batches/<datum>
   ```
   Voor een check is dit genoeg. Pas als de gebruiker verschillen wil doorvoeren: dezelfde aanroep
   met `--sql export/<datum>/sync.sql` (de SQL bevat modelnamen en blijft dus in `export/`).
   Lees het rapport kritisch en let vooral op:
   - **`! TERUG naar oudere versie`.** In eCon staat een oudere versie actief dan in de
     tool. Dat kan kloppen (bijv. een teruggedraaide versie), maar het kan ook betekenen
     dat er in de tool eerder iets onder het verkeerde model is geregistreerd. Noem het
     altijd apart. Kijk in de zips welke ouderversie het submodel aanroept, in alle
     omgevingen. Roept **dezelfde** ouderversie het submodel per omgeving op een andere
     versie aan, dan is die ouderversie in eCon zonder nieuw versienummer aangepast.
     Voorbeeld (okt 2026): Dorpelmodel 25.10.22 riep SubHefSchuifDorpelModel in TST aan
     op 25.10.22 en in ACC/PROD op 26.08.21. Volg de export, maar laat de gebruiker
     het in eCon nakijken.
     ```bash
     python -c "import sys; sys.path.insert(0,'tools'); from econ_naar_supabase import lees_zip; m,_=lees_zip(sys.argv[1]); d=m[(sys.argv[2],sys.argv[3])]; print([(l['submodel'],l['submodelversie']) for l in d['links']])" "../../econ-modellen/<klant>/batches/<datum>/Export TST 2.zip" Dorpelmodel 25.10.22
     ```
   - **Promoties zonder werk-item of ticket.** Die zijn prima, maar de release krijgt dan geen ticket.
   - **"Actief in de tool, niet in de export" en ketens zonder hoofdmodel in de Generic
     Model.** Het script ruimt die niet op. Vraag de gebruiker of ze weg mogen; zie
     "Opruimen" hieronder.
   - **Meldingen "wordt aangeroepen op X, Y"** zijn normaal: modellen die per keten een
     andere versie aanroepen. Promoties en registraties gaan alleen over hoofdmodellen;
     submodelversies volgen uit de koppelingen.

5. **Droog testen tegen live.** Draai de SQL in een transactie die eindigt met `rollback`,
   met een telling erbij:
   ```bash
   D=export/<datum>; sed 's/^commit;$//' $D/sync.sql > $D/sync_test.sql
   echo "select (select count(*) from model_versions) mv, (select count(*) from dependencies) deps, (select count(*) from deployment_logs) logs; rollback;" >> $D/sync_test.sql
   npx supabase db query --linked -f $D/sync_test.sql
   ```
   De toename moet kloppen met het rapport. Elke promotie loopt via `apply_release` en
   geeft één release met één DEPLOYED-regel, plus een REPLACED-regel als er al een versie
   stond; koppelingen gaan via `set_dependency`/`remove_dependency`. Alles komt dus ook in
   `activity_log` (gebruiker `cli`). Verwijder `sync_test.sql` daarna weer.

6. **Doorvoeren.** `npx supabase db query --linked -f export/<datum>/sync.sql` draait als één
   transactie, met `begin`/`commit` in het bestand zelf. Vraag eerst akkoord als het rapport
   iets onverwachts bevat, zoals TERUG-gevallen of grote aantallen promoties.

7. **Controleren.** Draai stap 4 nogmaals zonder `--sql`. Er mogen geen promoties,
   registraties of koppelingsverschillen meer over zijn. Draai ook `npx supabase db advisors --linked`.

8. **Rapporteren** aan de gebruiker:
   - welke promoties er zijn gedaan (per omgeving: model, van, naar)
   - welke registraties en TERUG-gevallen er waren
   - welke werk-items van status zijn veranderd
   - wat alleen is gemeld en niet aangepast
   - waar de back-up staat

## Opruimen (alleen na akkoord van de gebruiker)

Ketens zonder hoofdmodel in de Generic Model zijn meestal oude testketens. Een keten is
alleen een hoofdmodel; alles eronder volgt uit de koppelingen. Kijk eerst wat er aan
het hoofdmodel hangt. Doe dit op één regel: een `db query` met een meerregelige
SQL-string als argument geeft geen resultaat. Gebruik voor langere SQL `-f`.

```bash
npx supabase db query --linked "select m.name, (select string_agg(c.key, ',') from chains c where c.root_model_id = m.id) ketens, (select count(*) from work_items wi join model_versions mv on mv.id=wi.model_version_id where mv.model_id=m.id) wi, (select count(*) from deployment_log_versions d join model_versions mv on mv.id=d.model_version_id where mv.model_id=m.id) releases, (select count(*) from dependencies d join model_versions mv on mv.id=d.parent_version_id where mv.model_id=m.id) aanroepen from models m where m.name in ('<Hoofdmodel>')"
```

Heeft het hoofdmodel geen werk-items en geen releases, dan mogen keten en hoofdmodel
samen weg. De cascade ruimt dan versies, aanwezigheid en koppelingen op. Submodellen en
interfaces die het met andere ketens deelt, blijven staan.

```sql
begin;
delete from chains where key in ('<ketenkey>');
delete from models where name in ('<Hoofdmodel>') and organization_id = (select id from organizations where slug = 'buva');
commit;
```

Heeft het wel werk-items of releases, verwijder dan alleen de keten en meld het model.
Draai daarna stap 4 nog eens: de lijsten "niet in de export" moeten leeg zijn.

## Wat het script doet (en niet doet)

| Situatie | Actie |
|---|---|
| Nieuw model, nieuwe interface, versie of keten (hoofdmodel uit de Generic Model) | toevoegen |
| Hoofdmodel in de omgeving eronder al actief (in de tool of in de export) | promotie via `apply_release`: release + activeren + werk-item `REVIEW` (ACC) of `DONE` (PROD) |
| Hoofdmodel op een andere versie, niet eronder gezien | registratie: alleen aanwezig/actief zetten |
| Koppeling onder een ingelezen ouderversie wijkt af of ontbreekt | `set_dependency` vanuit de export |
| Koppeling onder een ingelezen ouderversie die de export niet kent | `remove_dependency` |
| Koppelingen onder oude ouderversies | laten staan (historie) |
| Model of keten niet meer in de export | alleen melden |

Submodelversies worden niet apart "actief gezet": in een keten draait een submodel op de
versie die zijn ouder aanroept, en dat zit in de koppelingen. De databasefuncties staan in
`supabase/migrations/014_rpcs.sql`; wijzigt die logica, pas dan `maak_sql` in
`tools/sync_export.py` mee aan.
