# InVibe Travel Manager

Gestionale web per viaggi di gruppo: pratiche, quote individuali, servizi acquistati, rate di pagamento e riconciliazione automatica dei bonifici in entrata.

**Stack**
- **Frontend**: HTML/CSS/JS vanilla in un unico file `index.html` (nessun framework, nessuna build, nessuna dipendenza esterna obbligatoria).
- **Backend**: funzione serverless `invibeData` su Base44, API JSON con persistenza su database.
- **Schema relazionale di riferimento**: [`schema.sql`](./schema.sql) — DDL PostgreSQL derivato dalle entità reali del backend.

## Link Demo Live

**https://alfio949-bot.github.io/invibe-travel-manager/**

## Istruzioni di avvio

- Aprire il link GitHub Pages qui sopra: l'app si apre direttamente sulla dashboard, senza login.
- In locale: servire la cartella con un qualsiasi server statico (es. `python3 -m http.server`) e aprire `index.html`.
- I dati demo sono precaricabili con i pulsanti **Demo Pratica** e **Demo Bonifici**, e sono persistiti sul backend `invibeData`: restano disponibili dopo un reload o cambiando dispositivo.
- Il pulsante **Reset** (icona cestino, con conferma) svuota tutte le tabelle demo.
- Gli stessi flussi accettano file reali tramite **Importa JSON** (pratica) e **Importa CSV** (movimenti bancari).

## Struttura dei Dati e Semplificazioni (Parte A1)

### Entità e rapporti

Il modello è composto da 6 entità. Pratica, Partecipante, Servizio, Rata e Pagamento sono le tabelle operative del backend `invibeData`; Utente è l'entità di base dell'ambiente (operatore o viaggiatore).

- **Pratica** (1:N con Partecipanti e Pagamenti) — identifica il viaggio: codice pratica univoco (`CASE-1001`), destinazione, date del turno e un **unico `virtual_iban` condiviso** da tutti i partecipanti della pratica. È l'anagrafica di riferimento per la riconciliazione: l'IBAN virtuale dice a quale pratica appartiene un bonifico.
- **Partecipante** (1:N con Servizi, Rate e Pagamenti) — persona iscritta alla pratica, con `external_id` (`P-001`) e nome completo. Aggrega i tre valori di sintesi mostrati in dashboard: `total_quota`, `paid_amount` e `remaining_amount`.
- **Servizio** — singola voce acquistata dal partecipante (es. `PACKAGE` Pacchetto viaggio 350,00 €, `NAVETTA` 100,00 €). La somma dei servizi determina la quota individuale del partecipante.
- **Rata** — le 3 scadenze della quota, con percentuali 40% / 30% / 30%. La prima e la seconda sono arrotondate al centesimo con `Math.round(total_quota * percent / 100 * 100) / 100`; la **terza è calcolata per differenza** (`total_quota - rata1 - rata2`), così la somma delle tre rate coincide sempre con la quota totale. Ogni rata porta il proprio `paid_amount` e `remaining_amount`.
- **Pagamento** — movimento bancario importato da CSV, attribuito tramite **IBAN virtuale** (individua la pratica) e **causale** (deve contenere sia il codice pratica sia il nome completo del partecipante). L'importo viene imputato a cascata sulle rate del partecipante in **ordine crescente di scadenza**: per ogni rata con residuo positivo si alloca `min(residuo_bonifico, rata.remaining_amount)`, poi si aggiornano i totali del partecipante come somma delle sue rate. Il `id_movimento` è univoco: i movimenti già importati vengono ignorati.
- **Utente** — operatore back-office InVibe oppure viaggiatore in area riservata. Nel prototipo esiste come entità di ambiente ma non è ancora collegata alla UI.

### Semplificazioni adottate

- **Nessun login e nessun controllo permessi nella UI**, come da traccia: la dashboard è pubblica e chiunque abbia il link può leggere e modificare i dati demo.
- **Matching della causale per corrispondenza esatta** di codice pratica e nome/cognome: nessuna gestione di pagamenti cumulativi per conto terzi (un bonifico = un partecipante) e nessuna gestione delle omonimie all'interno della stessa pratica.
- **Nessun ricalcolo storico** in caso di modifica dei servizi dopo un incasso: le rate già saldate restano come sono, senza storni né note di credito.
- I movimenti con IBAN o causale non riconosciuti non vengono registrati: sono conteggiati come "non attribuiti" nel riepilogo dell'importazione.

## Analisi dei Rischi e Contromisure (Parte B)

| Rischio | Conseguenza concreta per InVibe | Probabilità e Impatto | Contromisura proposta |
|---|---|---|---|
| **1. Pagamenti con causale errata, incompleta o bonifici duplicati** | Bonifici non riconciliati automaticamente, saldi errati, solleciti di pagamento inviati a clienti che hanno già pagato o doppio accredito dello stesso movimento. | Probabilità: Alta · Impatto: Alto | Vincolo UNIQUE su `id_movimento` a livello DB per bloccare duplicati; coda "Movimenti da riconciliare" con matching fuzzy e validazione manuale dell'operatore. |
| **2. Modifica servizi o ritiro partecipante a pagamenti già avviati** | Disallineamento tra nuovo totale dovuto e rate già incassate, possibile saldo negativo (credito verso il cliente) e perdita della tracciabilità contabile. | Probabilità: Media · Impatto: Alto | Immutabilità delle rate già saldate o parzialmente incassate; ricalcolo solo sulle rate future aperte e gestione di recessi/rimborsi tramite tabella dedicata di Note di Credito con audit log. |
| **3. Accesso non autorizzato ai dati sensibili dei partecipanti (GDPR)** | Esposizione di dati personali, documenti d'identità e stati di pagamento ad altri partecipanti della stessa pratica o a utenti esterni, con sanzioni GDPR e danno d'immagine. | Probabilità: Media · Impatto: Alto | Autenticazione robusta, Row-Level Security (RLS) sul database per isolare i dati per ruolo e pratica, cifratura dei dati sensibili e log degli accessi. |
| **4. Importazioni simultanee di movimenti bancari (Race Condition)** | Se due operatori importano lo stesso file CSV contemporaneamente, i saldi delle rate potrebbero sovrascriversi generando incongruenze nei totali. | Probabilità: Bassa · Impatto: Alto | Eseguire importazione e aggiornamento saldi in transazioni SQL atomiche (BEGIN...COMMIT) con lock di riga (SELECT FOR UPDATE) sul partecipante. |
| **5. Errori di arrotondamento sui calcoli finanziari (Floating Point)** | Scarti di centesimi tra la somma delle rate individuali, i pagamenti parziali e il totale complessivo della pratica in fase di chiusura contabile. | Probabilità: Media · Impatto: Medio | Uso esclusivo di tipi numerici esatti (NUMERIC(10,2) / centesimi interi) e calcolo dell'ultima rata sempre per differenza rispetto al totale. |

## Uso dell'Intelligenza Artificiale e tempo impiegato

Il prototipo è stato realizzato in circa **3 ore** con l'ausilio di assistenti AI (Base44 e LLM), usati per lo scaffolding dell'interfaccia, la funzione serverless `invibeData` e la generazione dello schema relazionale.
La modellazione delle entità e delle relazioni, la logica di imputazione a cascata dei bonifici sulle rate e l'analisi dei rischi sono state progettate e verificate direttamente, confrontando ogni singolo output numerico con la tabella dei risultati attesi della traccia (quota 800,00 €, incassato 250,00 €, residuo 550,00 €; rate 180/135/135 per il primo partecipante e 140/105/105 per il secondo).
I controlli sono stati ripetuti sul flusso completo: reset, import della pratica demo, import dei bonifici demo, verifica dei totali e verifica della persistenza dopo il reload.
Restano come limiti noti del prototipo l'assenza di autenticazione, l'impossibilità di gestire pagamenti cumulativi per conto terzi e l'assenza di storni bancari o note di credito.
